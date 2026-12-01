# Managed Runtime

Use `ManagedRuntime` when an application Layer owns services that should be
built once and shared across many requests or jobs, such as a thread-safe
application client or datasource name. Ordinary `EffectRuntime` remains the right
boundary when each run should acquire and release everything independently.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.ManagedRuntime@bxeffect;
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

DatabaseName = ServiceTag::of( "app/DatabaseName" );
// Configure this datasource through native BoxLang application settings.
ApplicationLive = Layer::succeed( DatabaseName, "applicationDB" );

runtime = ManagedRuntime::make( ApplicationLive );
try {
	value = runtime.runSync(
		Effect::service( DatabaseName ).flatMap( name => Effect::try(
			try: () => queryExecute(
				"SELECT id FROM records WHERE id = :id",
				{ id: { value: 1, sqltype: "integer" } },
				{ datasource: name }
			),
			catch: error => { _tag: "DatabaseError", message: error.message }
		) )
	);
} finally {
	closeExit = runtime.close();
}
```

Construction is lazy: the Layer starts on the first run. Concurrent first runs
share one build, and later runs reuse its private Context. Each run forks the
application memo, so a run that provides the application Layer, or one of its
merged Layers, reuses the application build instead of rebuilding it. A failed build closes
partial acquisitions and a later run retries. Each run still owns a separate
Scope, so request-local `acquireRelease`, finalizers, and child Fibers finish
without closing application services.

ManagedRuntime does not make a supplied service thread-safe. Share a native
datasource name or application-owned thread-safe pool/client, and acquire a
connection for the operation that uses it. One JDBC connection retained across
concurrent requests would share mutable transaction state. Native datasource
configuration and pool ownership remain with BoxLang; see the
[transaction recipe](native-integrations.md#jdbc-and-transactions).

## Closing

`close()` returns an `Exit`; `closeFuture()` returns a native BoxFuture of that
Exit. Once closing begins, new runs do not execute user work and fail with the
tagged expected error `ManagedRuntimeClosed`. Close requests interruption of
active runs, waits for their Scope cleanup, then releases managed Layer
resources once in LIFO order. Concurrent close calls share one completion.
Failed cleanup from runs interrupted by close is retained before managed-service
cleanup in the closing Exit. Completed runs already removed before close keep
their own outcomes; close does not replay their business errors.
The observer sees `scope:closing`, `scope:closed`, then `runtime:completed` for
the managed close outcome; observer failures remain diagnostic-only.

Interruption is still best effort for arbitrary code. If user code ignores
interruption, close waits rather than releasing a service that code may still
use.

`closeFuture()` returns a cancellation-isolated view of the shared shutdown.
Cancelling one caller's view does not cancel shutdown or another caller's wait.
Use `close()` or another `closeFuture()` view to await the final cleanup outcome.
Release failures from a partially built application Layer are retained when
closing overlaps its interrupted acquisition.

## Application-lived background work

Recurring jobs belong to the BoxLang Scheduler: let a scheduled task call
`runtime.runSync( program )` on each tick (see the
[Scheduler recipe](native-integrations.md#scheduled-tasks)). The Scheduler owns the timing, but
it does not order a long-lived consumer against the runtime's Layer services.
For a consumer that runs until the application stops, let the ManagedRuntime
own it. Then closing the runtime interrupts the consumer and waits for it to
finish before the services it uses are released.

Two calls give that ownership. `runtime.runFork( program )` starts a consumer
from outside any run. A program already running inside a run, such as a startup
program that must do some work first, starts one with `program.forkDetach()`.
A detached Fiber is not owned by the Scope of the run that forked it. It joins
the same active runs that `runFork` registers, and `close()` and `closeFuture()`
handle both the same way:

1. Close stops admitting work.
2. It interrupts every active run and detached Fiber, and waits for each to finish.
3. It releases the managed services once.

Cleanup failures from detached Fibers are kept, marked as cleanup, ahead of
managed-service cleanup in the closing Exit. Detaching while the runtime is
closing or closed yields an already-interrupted Fiber without running it.

For example, an outbox consumer starts when an application module loads. It
must stop before the datasource Layer is released on unload or reinit, so no
in-flight write loses its connection:

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.ManagedRuntime@bxeffect;
import models.effect.Queue@bxeffect;
import models.effect.Stream@bxeffect;
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

OutboxDatasource = ServiceTag::of( "app/OutboxDatasource" );

function onLoad() {
	variables.outbox = Queue::unbounded();
	variables.effectRuntime = ManagedRuntime::make(
		Layer::succeed( OutboxDatasource, "applicationDB" )
	);
	var markPublished = entry => Effect::service( OutboxDatasource ).flatMap( name => Effect::try(
		try: () => queryExecute(
			"UPDATE outbox SET published = 1 WHERE id = :id",
			{ id: { value: entry.id, sqltype: "integer" } },
			{ datasource: name }
		),
		catch: error => { _tag: "OutboxWriteError", message: error.message }
	) ).catchAll( error => Effect::sync( () => writeLog( text: error.message, type: "Error", log: "outbox" ) ) );
	var consumer = Stream::fromQueue( variables.outbox ).runForEach( markPublished );
	// The startup run requeues unpublished rows, then hands the consumer to the runtime.
	variables.effectRuntime.runSync(
		requeueUnpublished( variables.outbox ).flatMap( () => consumer.forkDetach() )
	);
}

function onUnload() {
	// Interrupts and awaits the consumer, then releases the datasource Layer once.
	var closeExit = variables.effectRuntime.close();
	if ( closeExit.isFailure() ) {
		writeLog( text: closeExit.cause().pretty(), type: "Error", log: "outbox" );
	}
}
```

A detached Fiber inherits the forking Context. Under a ManagedRuntime, the
application services in that Context stay valid until `close()`, which stops
the Fiber first. It also reuses application Layer builds when it provides one of
those Layers. Services provided by an enclosing `provide`, and resources acquired
in an enclosing Scope, are different. They are released when that region exits,
even while the detached Fiber still runs. If the detached Fiber needs such a
service beyond the region, provide the Layer inside the detached program
(`worker.provide( layer ).forkDetach()`). Each detached Fiber starts with its
own Scope and Layer memo, so it builds those services itself and releases them
when it ends. It never reuses a build from the region that forked it.

Under a plain `EffectRuntime`, nothing owns a detached Fiber. It keeps running
after the forking run's Scope closes, so keep the returned Fiber and interrupt
it when the work should stop.

## Application lifecycle recipe

Keep ownership explicit in `Application.bx`; BX Effect does not install a
global runtime or lifecycle interceptor:

```boxlang
function onApplicationStart() {
	var cacheTag = ServiceTag::of( "app/Cache" );
	application.effectRuntime = ManagedRuntime::make(
		Layer::effect( cacheTag, Effect::sync( () => cache( "default" ) ) )
	);
	return true;
}

function onApplicationEnd( applicationScope ) {
	var closeExit = arguments.applicationScope.effectRuntime.close();
	if ( closeExit.isFailure() ) {
		writeLog(
			text: closeExit.cause().pretty(),
			type: "Error",
			log: "application"
		);
	}
}
```

Do not place the managed Context or Layer memo in application scope. Store only
the runtime instance so its state and services remain encapsulated.

Build request programs in the request that will run them. The complete
[Application.bx](https://github.com/tonyjunkes/bx-effect/blob/main/examples/application/Application.bx)
and [request example](https://github.com/tonyjunkes/bx-effect/blob/main/examples/application/index.bxs)
show native startup, repeated requests, logging observation, and application-end
cleanup. The native cache provider is supplied as an externally owned service;
closing the ManagedRuntime finalizes its work without shutting that provider down.

For WireBox-owned services, the [framework recipes](native-integrations.md#wirebox-and-coldbox)
map one runtime explicitly and close it before injector or ColdBox service teardown,
including reinitialization. The framework owns the supplied service instances.

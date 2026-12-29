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
	if ( closeExit.isFailure() ) {
		println( closeExit.cause().pretty() );
	}
}
```

Construction is lazy: the Layer is built on the first run. Concurrent first
runs share one build, and later runs reuse it. A run that provides the
application Layer, or one of its merged Layers, reuses the application build
instead of rebuilding it (see [Layer sharing](services-and-layers.md#layer-sharing)).
A failed build closes partial acquisitions and a later run retries. Each run
still owns a separate Scope, so request-local `acquireRelease`, finalizers, and
child Fibers finish without closing application services.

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
If shutdown interrupts a `runSyncExit()` call, the caller waits for that
run's finalizers and receives its terminal Exit, including cleanup failures.
Failed cleanup from runs interrupted by close is retained, marked as cleanup,
before managed-service cleanup in the closing Exit, as are release failures
from an application Layer build that close interrupted. Runs that completed
before close keep their own outcomes; close does not replay their business
errors. An [observer](observability.md) sees `scope:closing`, `scope:closed`,
then `runtime:completed` for the close outcome.

Interruption is best effort for arbitrary code. If user code ignores
interruption, close waits rather than releasing a service that code may still
use.

`closeFuture()` returns a cancellation-isolated view of the shared shutdown.
Cancelling one caller's view does not cancel shutdown or another caller's wait.
Use `close()` or another `closeFuture()` view to await the final cleanup outcome.

## Application-lived background work

Use `runtime.runFork( program )` to start a worker with its own run Scope
and the application services. For example, a request might preview a record
with a temporary catalog while a refresh writes the production copy.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.ManagedRuntime@bxeffect;
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

Catalog = ServiceTag::of( "app/Catalog" );
live = Layer::effect( Catalog, Effect::acquireRelease(
	Effect::sync( () => openCatalog() ),
	client => Effect::sync( () => client.close() )
) );
runtime = ManagedRuntime::make( live );

function refresh( recordId ) {
	return Effect::service( Catalog ).flatMap( client =>
		Effect::sync( () => client.refresh( recordId ) )
	);
}

preview = Effect::service( Catalog ).map( client => client.find( 11 ) );
record = runtime.runSync( preview.provideService( Catalog, previewClient ) );
worker = runtime.runFork( refresh( record.id ) );
```

Here `openCatalog` and `previewClient` come from the application. The worker
receives the ID and resolves its own client. It cannot inherit the preview
binding. Avoid closing over the temporary client, request object or an open
connection. Keep the Fiber to observe its outcome. For example, a command
that needs the result before it exits can call `worker.joinSync()`.

At application shutdown, inspect `runtime.close()` even if the worker already
finished. Closing waits for active work and finalizers before closing the
catalog. A later `runFork` returns a Fiber with a `ManagedRuntimeClosed`
failure and never runs the program. For calendar jobs, let the
[BoxLang Scheduler](native-integrations.md#scheduled-tasks) start each run.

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

Build request programs in the request that will run them. The complete
[Application.bx](https://github.com/tonyjunkes/bx-effect/blob/main/examples/application/Application.bx)
and [request example](https://github.com/tonyjunkes/bx-effect/blob/main/examples/application/index.bxs)
show native startup, repeated requests, logging observation, and application-end
cleanup. BoxLang owns the native cache provider. Resolving it with
`Layer::effect` registers no release, so runtime shutdown leaves it open.

For WireBox-owned services, the [framework recipes](native-integrations.md#wirebox-and-coldbox)
map one runtime explicitly and close it before injector or ColdBox service teardown,
including reinitialization. The framework owns the supplied service instances.

# Resource Safety

`acquireRelease` registers an acquired resource in the running Scope. Releases
run exactly once in LIFO order after success, expected failure, defects, or interruption.
A timeout requests interruption. Cleanup can finish after the deadline.

A successful acquisition installs its release before the runtime observes a
pending interruption. Acquisition waits remain interruptible. Wrap the actual
resource-producing Effect with `acquireRelease` before adding user `map` or
`flatMap` work, so cleanup already owns the resource if that work fails. If a
closing Scope rejects registration, the runtime releases the resource immediately
and retains any cleanup failure alongside the registration defect.

```boxlang
connection = Effect::acquireRelease(
	Effect::sync( () => datasource.getConnection() ),
	db => Effect::sync( () => db.close() )
);
```

Use `ensuring` for an unconditional cleanup Effect and `onExit` when cleanup
needs the complete `Exit`. If cleanup fails, BX Effect retains that failure: it
replaces a prior success or is appended sequentially to the program Cause. The
retained leaves report `isCleanup()`; see [error model](error-model.md#inspecting-a-cause).

Use `onInterrupt( cleanup )` when work is needed only for cancellation, such as
logging a client disconnect or application reinit that stopped a long report.
The cleanup runs when the Cause contains an interruption and is skipped for
success, expected failure, and defects. Ordering and retention of a failing
cleanup match `onExit`:

```boxlang
report = buildReport( reportId )
	.onInterrupt( Effect::sync( () => writeLog( "report #reportId# cancelled" ) ) );
```

Use `Effect::scoped(program)` when several acquisitions and forked children
should share a shorter lifetime than the entire runtime run:

```boxlang
saved = Effect::scoped(
	Effect::acquireRelease(
		Effect::sync( () => datasource.getConnection() ),
		db => Effect::sync( () => db.close() )
	).flatMap( db => saveBatch( db ) )
);

program = saved.flatMap( result => notifySaved( result ) );
```

Construction is lazy. Every execution creates a fresh local Scope. When its
body finishes on any exit, the Scope stops child admission, interrupts and
awaits its admitted Fibers, then runs all releases once in LIFO order. Following
work and recovery outside `scoped` begin only after this cleanup finishes.
Interruption remains cooperative; slow child work or cleanup can extend the
lifetime. Cleanup failures replace success or follow the body's Cause in
sequence, and outer `catchCause` can recover the complete failure.

The run's root Scope closes the same way when the run ends. Once a Scope begins
closing, it rejects newly registered finalizers and child Fibers, so late work
cannot escape the lifetime that owns its cleanup or use a resource after its
release. Cleanup failures of children that are interrupted at shutdown, or that
lose a race, are retained in the same way; see
[racing and fallbacks](concurrency.md#racing-and-fallbacks).

Nested scopes close from the inside out. Resources and children already owned
by an outer Scope keep their outer lifetime; inherited Context bindings remain
available. Return computed values from a local Scope: a resource acquired
inside it has already been released by the time following work receives its
result. Layer builds made inside the local Scope belong to their provide and
are released when it exits; see [services and Layers](services-and-layers.md) for provisioning placement.

Use `Effect::acquireUseRelease(acquire, use, release)` for a shorter lifetime,
such as one connection per batch item. Release runs before the following Effect
or outer recovery, rather than waiting for the root Scope to end. The release
callback receives `(resource, useExit)`; failed acquisition never calls use or release.
The acquisition handoff and cleanup failure rules above also apply here.

```boxlang
saved = Effect::acquireUseRelease(
	Effect::sync( () => datasource.getConnection() ),
	db => saveBatch( db ),
	( db, useExit ) => Effect::sync( () => db.close() )
);
```

## Forking into an outer Scope

`fork()` admits a child to the current Scope, so a child forked inside
`Effect::scoped` stops when that region closes. When work must outlive a
shorter region, capture an enclosing lifetime with `Effect::scope()` and fork
into it with `forkIn( targetScope )`. `Effect::scope()` succeeds with the Scope
of the current region, including a Layer provision, or the run's root Scope.

A request can read a page and start a cache refresh before it closes the
database connection. The refresh needs the page keys and the outer cache
service. It can keep working while the inner Scope releases the connection.

```boxlang
refresh = keys => Effect::service( CacheClient ).flatMap( client =>
	Effect::sync( () => client.refresh( keys ) )
);

handler = Effect::scope().flatMap( owner =>
	Effect::scoped(
		Effect::acquireRelease(
			Effect::sync( () => datasource.getConnection() ),
			db => Effect::sync( () => db.close() )
		).flatMap( db => loadPage( db ) )
			.flatMap( page => refresh( page.keys ).forkIn( owner ) )
	).flatMap( worker => worker.join() )
).provide( cacheLive );
```

Here `cacheLive` supplies `CacheClient`. The outer program joins the worker
after the connection closes and before releasing the cache service. If a
failure prevents the join, the owner still interrupts and awaits the worker.

Admission is atomic. `forkIn` either admits the child to the target Scope or,
if that Scope is already closing or closed, returns an interrupted Fiber
without running the child. Interrupting the forking Fiber after `forkIn` starts
never leaves a child outside its Scope; the target still interrupts and awaits
it. A worker targeting an enclosing Scope sees services available to that
owner. If a temporary Layer replaced a client, the worker gets the outer
binding or a missing-service defect. Capture the target where the
worker's services are visible. A worker submitted by another Fiber still
uses that target's bindings. The same rule applies to members of an
outer FiberSet and shared cached work. A closure can still capture a handle directly. Pass durable
data such as page keys and resolve the client inside the worker.

Starting a native future directly does not register it as a child. Use
`fork` or `forkIn` for background work that uses a scoped resource. Recurring background jobs
belong in the BoxLang Scheduler; see
[scheduled tasks](native-integrations.md#scheduled-tasks).

## The Scope class

Use the Scope returned by `Effect::scope()` as a target for `forkIn`.
The runtime manages admission and shutdown. For application workers
that should survive a request, start an independent run with
[ManagedRuntime.runFork](managed-runtime.md#application-lived-background-work).

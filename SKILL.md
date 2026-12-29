---
name: bx-effect
description: "Use when building or reviewing BoxLang workflows with BX Effect 3.x, including expected failures, native futures, resource cleanup, service lifetimes, bounded concurrency, retries and Streams."
---

# Compose BoxLang workflows with BX Effect

Use BoxLang 1.20.1+ and Java 21+. Install with `install-bx-module bx-effect`
or `box install bx-effect`. Restart an existing runtime to activate `bxeffect`.
Import each class from the module in the file that uses it. Imported names
are reserved case-insensitively. Prefer `program`, `outcome` and `failureCause`
for local variables.

Keep ordinary calculations in functions. Use native JSON, validation, HTTP,
JDBC, files, logging, BoxCache, configuration and the Scheduler. Bring steps
into one Effect when they share failure handling, cleanup or cancellation.

## Build lazily and run once at the boundary

```boxlang
import models.effect.Effect@bxeffect;

program = Effect::try(
	try: () => jsonDeserialize( '{"name":"Ada"}' ),
	catch: error => { _tag: "InvalidProfile" }
)
	.catchTag( "InvalidProfile", error => Effect::succeed( { name: "Guest" } ) )
	.map( profile => profile.name );

println( Effect::runSync( program ) ); // Ada
```

- `succeed(value)` holds a value already evaluated by BoxLang. Defer work
  with `sync( () => load() )` and defer creating an Effect with `suspend`.
- `map(fn)` transforms success with a pure function. `flatMap(fn)` uses the
  value to choose the next Effect. `tap(fn)` runs an Effect and keeps the
  original value if it succeeds.
- `andThen(nextEffect)` runs an independent next step only after success.
  BoxLang evaluates the argument when constructing the chain. Put work
  inside the supplied description.
- Compose within the current run. Calling a runner inside a mapper starts
  another run with its own Scope.

| Boundary | Result |
| --- | --- |
| `Effect::runSync(program)` | Value or thrown `bxeffect.EffectFailureException` |
| `Effect::runSyncExit(program)` | Exit containing the value or full Cause |
| `Effect::runFuture(program)` | Native BoxFuture of the value, exceptional on failure |
| `Effect::runFutureExit(program)` | Native BoxFuture of an Exit |
| `Effect::runFork(program)` | Running Fiber |

The same runners are available on a configured `EffectRuntime` and a
`ManagedRuntime`. `runFuture` returns without waiting. Calling `get()` blocks.
Prefer the default `io-tasks` executor when work waits for children. A bounded
pool can starve if every worker waits for work queued to the same pool.

## Preserve failure channels

- Use native Attempt for absence, Result for success or expected failure,
  Exit for complete outcomes. Attempt cannot hold null.
- Use `Effect::fail( { _tag: "InvalidRow" } )` for a domain rejection.
  Use named `Effect::try( try: thunk, catch: mapper )` to classify synchronous
  exceptions. For a native BoxFuture use `Effect::tryBoxFuture` with a factory
  that starts fresh work each time. `fromBoxFuture` treats rejection as a
  defect. Native cancellation remains interruption.
- A thrown exception from `sync`, a transformation or an error mapper is a
  defect. `catchAll`, `catchTag` and `retry` use the first primary Fail only
  when the Cause contains no defect or retained cleanup failure. A pending
  interruption still applies. `mapError` maps every Fail in place.
- `result()` captures success or a recoverable failure. `ignore()` discards
  either. `catchDefect` handles the first defect unless cleanup failed.
  Use `catchCause` only to handle the complete Cause deliberately.
  Inspect `reasons()` in order and check `isCleanup()` on each leaf.

## Own resources and services

Wrap acquisition before transforming or using a handle. This example takes
an application path and returns file contents while the Scope closes the file.

```boxlang
contents = Effect::scoped(
	Effect::acquireRelease(
		Effect::try(
			try: () => fileOpen( path, "read" ),
			catch: error => { _tag: "FileOpenError", message: error.message }
		),
		handle => Effect::sync( () => fileClose( handle ) )
	).flatMap( handle => Effect::sync( () => fileRead( handle ) ) )
);
```

- `acquireRelease` registers release on successful acquisition.
  `acquireUseRelease(acquire, use, release)` releases immediately after use
  with `(resource, useExit)`. `ensuring` runs cleanup on every exit,
  `onExit` supplies the Exit and `onInterrupt` handles interruption.
- A closing Scope stops admission, interrupts and awaits children, then runs
  all releases once in reverse order. Return computed values. A failed
  release joins the original Cause and cannot be discarded by typed recovery.
- Keep native transactions synchronous on one execution path. A failed Exit
  is data, so explicitly roll back or throw inside the transaction. Concurrent
  branches cannot share the caller's transaction. Avoid automatic write retries.

```boxlang
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

Catalog = ServiceTag::of( "app/Catalog" );
live = Layer::effect( Catalog, Effect::acquireRelease(
	Effect::sync( () => openCatalog() ),
	client => Effect::sync( () => client.close() )
) );

lookup = Effect::service( Catalog ).map( client => client.find( 11 ) );
requestProgram = lookup.provide( live );
```

- `provideService(tag, value)` and `provide(context)` change visible bindings
  only. Missing required services are defects. `serviceOption(tag)` yields an
  Attempt. Nested provision restores outer bindings on every exit.
- `Layer::succeed(tag, value)` supplies an existing value. `Layer::effect`
  builds one. `Layer::merge` builds in declaration order. `program.provide(layer)`
  finishes ordinary children and releases local resources before closing
  services acquired here. Nested provides reuse enclosing builds. Siblings
  build separately. `{ local: true }` and `Layer::fresh(layer)` rebuild.
- Share thread-safe services across requests with
  `models.effect.ManagedRuntime@bxeffect`. Create `ManagedRuntime::make(live)`
  at application startup. Runs share a lazy application build and each gets
  an isolated Scope. Start background work with `runtime.runFork(program)`.
  Pass durable IDs and resolve services inside the worker. Avoid capturing
  temporary request objects or connections.
- Inspect the Exit from `runtime.close()` or the BoxFuture from
  `runtime.closeFuture()`. Closing rejects submissions with `ManagedRuntimeClosed`,
  interrupts and awaits active work, then releases services once. In WireBox
  or ColdBox, map the runtime explicitly and close it before container teardown
  or reinitialization. Keep Effect and Layer as imports.

## Choose a concurrency policy

`Effect::all` takes an array or named struct of Effects and retains shape,
keys and input order. `Effect::forEach` calls `(value, index)` lazily for an
array, starting at index 1. Both default to sequential `"failFast"` execution.

```boxlang
batch = Effect::forEach(
	rows,
	( row, index ) => Effect::try(
		try: () => jsonDeserialize( row ),
		catch: error => { _tag: "InvalidRow", rowNumber: index }
	),
	{ concurrency: 4, mode: "result" }
);
```

- Limit I/O with a positive `concurrency`. Use `"unbounded"` only when all
  items can safely start together. Fail-fast stops new work, interrupts and
  awaits siblings. `"accumulate"` waits for all and retains Causes in order.
  `"result"` keeps successes and purely expected failures as Results. A mixed
  Cause with interruption, a defect or failed cleanup fails the collection.
- `race(a, b)` and `raceAll(programs)` select the first success.
  `raceFirst(a, b)` and `raceAllFirst(programs)` take the first completion.
  Races await losers and retain failed cleanup. `firstSuccessOf(programs)`
  tries sequential fallbacks under typed recovery.
- `fork()` creates an owned child. `Effect::scope()` identifies the current
  owner. Use `forkIn(outerScope)` for a worker within the run that needs to
  outlive a smaller region. Longer-lived work uses its owner's bindings.
- Compose `worker.join()` for the value or Cause, `worker.await()` for the Exit,
  or `worker.interrupt()` to request cancellation and await finalization.
  Discarding any of these Effects does nothing. Blocking calls are `joinSync()`,
  `awaitSync()` and `interruptSync()`. `poll()` and `isDone()` inspect immediately.
  `requestInterrupt()` signals now. Inspection can show interruption during
  cleanup. All six waits include cleanup. `awaitTermination()` waits and
  returns the handle.
- `cached()` produces an Effect sharing one execution and replaying its Exit
  per run. Cancelling one waiter leaves the others alone. An owner-interrupted
  execution can retry. Use BoxCache for keyed caching or expiry across runs.

## Retry and time

```boxlang
import models.effect.Schedule@bxeffect;

policy = Schedule::exponential( 100 )
	.maxDelay( 1000 )
	.and( Schedule::recurs( 3 ) )
	.upTo( 10, "seconds" );
retried = Effect::scoped( readAttempt ).retry( policy );
```

Retry only transient errors of safe operations. `recurs(3)` permits three
retries after the initial attempt. `maxDelay` caps a wait. `upTo` checks the
final delay and the clock on waking. No new attempt starts at or beyond the
deadline. An active attempt can finish later. `timeout` requests cooperative
interruption and awaits cleanup. Keep native I/O deadlines.

`repeat` continues after success. `spaced` waits from completion. `fixed`
targets starts and skips missed intervals. `Schedule::cron` aligns waits
within a run. For deterministic tests inject a
`models.effect.testing.TestClock@bxeffect` as the runtime's `clock`.

## Streams and coordination

A Stream consumer returns an Effect. Each consumption pulls on demand and
closes on every exit. `stream.provide(layer)` keeps one Layer lifetime through
open, pulls and close. Use `runForEach` or `runFold` for large inputs.
`runCollect` holds all output.

- `mapEffect(fn, { concurrency: 8 })` bounds running and completed results
  waiting for delivery together. Add `unordered: true` for completion order.
  `merge` and `Stream::mergeAll` preserve order within each source. Early
  termination awaits active work before releasing the source.
- `groupedWithin(100, 5, "seconds")` times from the first item and emits on
  size or time. Normal completion flushes a nonempty partial batch. Failure
  propagates without flushing pending items.
- Deferred signals once. Semaphore brackets access with `withPermit`.
  Ref update functions may retry and must be pure. SynchronizedRef serializes
  writes and runs each admitted effectful update once. FiberSet supervises
  changing membership under its owning Scope.
- Shut down application-owned Queues and PubSub hubs explicitly.
  `Stream::fromQueue` borrows the Queue and drains buffered items on shutdown.
  `Stream::fromPubSub` owns only its subscription.

For diagnostics, supply a runtime `observer`. The LoggingObserver adapter
writes event metadata by default. Keep payloads out of logs. Consult the
[public API](https://github.com/tonyjunkes/bx-effect/blob/main/docs/public-api.md)
for supported imports and methods, using the matching release tag for your
installed version.

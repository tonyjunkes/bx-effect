---
name: bx-effect
description: "Use this skill when building BoxLang application workflows with bx-effect: lazy Effects, expected errors and defects, scoped resources, Context and Layers, ManagedRuntime ownership, concurrency, retries, and Streams."
---

# bx-effect: Compose BoxLang Workflows

## Installation and imports

Requires BoxLang 1.18.0+ and Java 21+. Install the module with either CLI:

```bash
install-bx-module bx-effect
# CommandBox
box install bx-effect
```

The package slug is `bx-effect`; its activated module name is `bxeffect`.
Use module imports after registration and activation:

```boxlang
import models.effect.Effect@bxeffect;

program = Effect::sync( () => 21 ).map( value => value * 2 );
println( Effect::runSync( program ) ); // 42
```

BX Effect has its own API; TypeScript Effect APIs are not interchangeable. Since
2.0, the names shared with Effect 4 mean the same thing: `race` and `raceAll`
take the first success, `raceFirst` the first completion, `firstSuccessOf` tries
alternatives in order, `all` is sequential by default, typed recovery handles the
first expected failure, and each `provide` forks the Layer memo. It differs on
purpose: there is no `Effect.gen` (chain with `flatMap`), `Attempt` replaces
`Option`, `catchAll` keeps its name, the Cause stays a tree, and typed recovery
never discards a failure retained from cleanup. Use native BoxLang HTTP, JDBC,
cache, logging, and Scheduler facilities inside Effects. The module adds
execution and ownership semantics around them. For Schema use `isValid`, for
Cache BoxCache, for Pool a JDBC datasource, for Config `getSystemSetting`, and
for cron jobs the Scheduler. Code written for 1.x may need changes; see the
[migration guide](https://github.com/tonyjunkes/bx-effect/blob/main/docs/migrating-to-2.0.md)
and [Coming from Effect](https://github.com/tonyjunkes/bx-effect/blob/main/docs/coming-from-effect.md).

## Build lazily, run at the boundary

Put work inside the supplied callback. `Effect::sync( () => loadUser() )`
defers the call; invoking `loadUser()` before constructing the Effect does not.
Use `Effect::suspend( () => ... )` when the callback itself returns an Effect.

| Operation | Callback/result |
| --- | --- |
| `sync(thunk)` | Synchronous success value; thrown exceptions become defects. |
| `map(mapper)` | Transform a success value synchronously. |
| `flatMap(mapper)` | Return the next Effect. |
| `tap(callback)` | Return an Effect while retaining the original success value. |
| `fromBoxFuture(factory)` | Lazily obtain a native BoxFuture; exceptional completion is a defect. |
| `tryBoxFuture(try: factory, catch: mapper)` | Lazily map ordinary factory/future errors to expected failures; cancellation remains interruption. |

Choose one outer execution boundary. Compose nested operations with `flatMap`
rather than repeatedly running them, so they share Context and Scope.

| Boundary | Result |
| --- | --- |
| `Effect::runSync(program)` | Value, or thrown `bxeffect.EffectFailureException`. |
| `Effect::runSyncExit(program)` | Exit containing the value or complete Cause. |
| `Effect::runFuture(program)` | Native BoxFuture of the value; failure completes exceptionally. |
| `Effect::runFutureExit(program)` | Native BoxFuture of an Exit. |
| `Effect::runFork(program)` | Fiber with `await`, `join`, `poll`, and `interrupt`. |

`runFuture` does not wait for completion; calling its future's `get()` does.
Imported class names are reserved case-insensitively: use locals such as
`program`, `outcome`, and `failureCause`, not `effect`, `exit`, or `cause`.

## Expected errors, defects, and interruption

Use `fail(error)` for domain failures, preferably with a stable `_tag`.
Use the named-argument `try` constructor to map an operation's exceptions:

```boxlang
program = Effect::try(
	try: () => JSONDeserialize( "invalid JSON" ),
	catch: error => { _tag: "InvalidInput", message: error.message }
).catchTag( "InvalidInput", error => Effect::succeed( { name: "Guest" } ) );

outcome = Effect::runSyncExit( program );
if ( outcome.isSuccess() ) {
	println( outcome.value().name ); // Guest
} else {
	println( outcome.cause().pretty() );
}
```

`catchAll`, `catchTag`, and the other typed-recovery operators handle the first
primary expected failure of a Cause that holds no defect and no retained cleanup
failure; any other Cause, such as a failed release after success, propagates
unchanged. `mapError` maps every expected failure in place. Exceptions from
`sync`, transformations, and handlers remain defects; cancellation remains
interruption. Use `catchCause` only when deliberately handling the full Cause,
and `Effect::failCause(failureCause)` to re-emit it without losing information.
Use native Attempt for presence/absence, Result for success/expected failure,
and Exit for complete outcomes including defects and interruption.

Small operators follow the same rule: `result()` succeeds with a `Result`,
`ignore()` discards success and expected failure, `retryOrElse(policy, fallback)`
runs `fallback` with the final failure, and `catchDefect(handler)` contains a
defect at a boundary. `timeoutOption(duration, unit)` succeeds with an empty
Attempt when the deadline passes, `onInterrupt(cleanup)` runs only on
interruption, and `Effect::serviceOption(tag)` reads an optional service. An
Attempt cannot hold null, so a null success or a service bound to null reads as
empty; use `timeout(duration).catchTag("TimeoutError", handler)` when a null
success matters.
`cause.reasons()` lists the `Fail`, `Die`, and `Interrupt` leaves in order, and a
leaf's `isCleanup()` separates a retained cleanup failure from the primary one.

For native async APIs, choose `tryBoxFuture` when errors should reach `catchTag`
or `retry`. Its mapper receives the operation error without native completion
wrappers. Throwing mappers and invalid factory returns are defects; fatal
platform conditions bypass mapping. For example, with an existing `requestUrl`:

```boxlang
requestProgram = Effect::tryBoxFuture(
	try: () => http( requestUrl ).get().timeout( 10 ).sendAsync(),
	catch: error => { _tag: "HttpTransportError", message: error.message }
);
```

## Services and application ownership

Import service APIs separately and provide explicit implementations:

```boxlang
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

Greeting = ServiceTag::of( "app/Greeting" );
GreetingLive = Layer::succeed( Greeting, { prefix: "Hello" } );
greet = Effect::service( Greeting ).map( service => service.prefix & ", Ada!" );
println( Effect::runSync( greet.provide( GreetingLive ) ) ); // Hello, Ada!
```

Context bindings are immutable and nested provisioning restores the previous
Context on every exit. Missing services are wiring defects. `Layer::effect`
builds from an Effect. `Layer::scoped` is its resource-producing alias: pass an
Effect that registers release with `acquireRelease`; it adds no release itself.
`Layer::merge` builds in declaration order, allowing later recipes to consume
earlier services. Each `provide` reuses builds of enclosing provides and
releases its own builds when the program exits; sibling provides build
separately. `provide( layer, { local: true } )` and `Layer::fresh( layer )`
rebuild. Separate runtime runs build independently.

For services shared across requests or jobs, use an explicitly owned runtime.
Using `GreetingLive` and `greet` above:

```boxlang
import models.effect.ManagedRuntime@bxeffect;

runtime = ManagedRuntime::make( GreetingLive );
try {
	println( runtime.runSync( greet ) );
	println( runtime.runSync( greet ) );
} finally {
	closeOutcome = runtime.close();
	if ( closeOutcome.isFailure() ) {
		println( closeOutcome.cause().pretty() );
	}
}
```

Construction is lazy; concurrent first runs share one Layer build. Closing
rejects new runs with expected `ManagedRuntimeClosed`, interrupts and awaits
active run cleanup, then releases managed services once. At application scope,
create the runtime at startup and close it at application end. Each request
builds a fresh program with its own input. Shared services must be thread-safe;
use a datasource name or pool instead of sharing one JDBC connection.
Each `closeFuture()` call returns an isolated wait on shared shutdown; canceling
one wait does not cancel cleanup or poison other callers.

WireBox/ColdBox integrations map a runtime instance explicitly; static Effect
and Layer APIs stay imports. Close it before container services disappear,
including ColdBox reinitialization. See the
[framework recipes](https://github.com/tonyjunkes/bx-effect/blob/main/docs/native-integrations.md#wirebox-and-coldbox)
for binder and interceptor ownership. The kernel installs no lifecycle hooks.

## Resources and shorter lifetimes

Wrap resource-producing work before transforming or using the acquired handle.
For an existing file path, `path`:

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
println( Effect::runSync( contents ) );
```

`acquireRelease` ties release to the current Scope. `scoped` creates a shorter
lifetime: it finishes children and cleanup before following work or outer
recovery. Return computed values rather than handles already released by that
Scope. `acquireUseRelease(acquire, use, release)` offers a single-resource
lifetime; its release callback receives `(resource, useExit)`.
`ensuring(cleanup)` always runs an Effect; `onExit` supplies the full outcome.
Cleanup runs once in LIFO order on every exit and retains cleanup failures.

## Concurrency and time

```boxlang
program = Effect::forEach(
	[ 1, 2, 3 ],
	( value, index ) => Effect::sync( () => value * 2 ),
	{ concurrency: 2, mode: "accumulate" }
);
println( arrayToList( Effect::runFuture( program ).get() ) ); // 2,4,6
```

`forEach` and `all` default to sequential work in the current interpreter, with
no child Fibers; set `concurrency` (an integer or `"unbounded"`) to run branches
in parallel. Both default to fail-fast. Explicit `accumulate` waits for all
branches and combines Causes in input order. Set a concurrency limit for I/O.
Use `fromBoxFuture(() => nativeAsyncCall())` to keep future creation lazy.
`race` (alias `raceAll`) resolves with the first success and fails only when
every contender fails; `raceFirst` resolves with the first completion. Both
interrupt and await losers, including finalizers. `firstSuccessOf` is not a
race: it tries alternatives sequentially as `orElse` fallbacks, never runs one
after a success, and stops at a defect or a retained cleanup failure.
Fibers are owned by their Scope; interruption is best effort, and cleanup is
awaited before their owning lifetime ends. `Effect::scope()` yields the current
Scope and `program.forkIn(scope)` starts a Fiber owned by that Scope, so a worker
can outlive an inner `scoped` region and still stop with the outer one.
`program.forkDetach()` leaves the Scope: a plain runtime needs the application to
interrupt it, while a `ManagedRuntime` interrupts and awaits it on `close`.
`program.cached()` is a per-run memo: each run that uses it runs the source once
and shares nothing with other runs; use BoxCache for TTL or cross-request caching.

```boxlang
import models.effect.Schedule@bxeffect;

policy = Schedule::exponential( 100 ).maxDelay( 1000 ).and( Schedule::recurs( 3 ) );
retried = Effect::scoped( program ).retry( policy ).timeout( 5, "seconds" );
```

`retry` handles expected failures; `recurs(3)` allows three retries after the
initial attempt. `maxDelay` caps each wait, not total elapsed time; put it after
modifiers that can increase waits. `upTo(duration, unit)` stops scheduling new
attempts after a total budget without interrupting a running one (`timeout`
does), and `addDelay(fn)` adds a computed wait such as `Retry-After`. `spaced` waits after completion; `fixed`
targets start times and skips missed intervals. Use native Scheduler for calendar
recurrence; `Schedule::cron( expression, timezone )` only aligns a retry or repeat
wait inside one run to a cron fire time. Timeouts request interruption and await cleanup: arbitrary blocking
code may outlast the deadline. Configure native I/O deadlines separately.
For deterministic time tests, inject `models.effect.testing.TestClock@bxeffect`
through `new EffectRuntime( { clock: testClock } )`; it requires no TestBox.

## Streams and coordination

```boxlang
import models.effect.Stream@bxeffect;

firstTwo = Stream::fromArray( [ 1, 2, 3 ] )
	.mapEffect( value => Effect::sync( () => value * 2 ) )
	.take( 2 )
	.runCollect();
println( arrayToList( Effect::runSync( firstTwo ) ) ); // 2,4
```

Streams are reusable descriptions; consumers return Effects. Each consumption
pulls on demand and closes its cursor on every exit. `mapEffect`, `flatMap`, and
consumers run sequentially by default. Opt into bounded concurrent mapping with
`.mapEffect(load, { concurrency: 8 })`; add `unordered: true` for completion-order
output. The window counts running and completed-undelivered mappings. A subsequent
pull refills it; `take(1)` may start up to eight mappings and awaits their cleanup.
Concurrent mappers have local Scopes, so return computed values rather than
locally acquired handles. Fail-fast cleanup precedes outer recovery; return
`Result` values for recoverable per-item failures. Fan in independent pull-based
sources with `a.merge(b)` or `Stream::mergeAll(streams, { concurrency: N })`:
each source keeps its order, runs at most one value ahead, and every opened
source closes before following work or recovery. `runCollect` retains all
outputs; prefer `runForEach` or `runFold` for incremental processing.
Use Deferred for one-shot signaling, Semaphore `withPermit` for scoped permits,
Ref for shared state updated by pure functions (SynchronizedRef when the update is
itself an Effect),
Queue for FIFO buffering, and PubSub for broadcast. Use FiberSet for workers
started one at a time as events arrive and owned by one Scope (its `join` is
fail-fast on the first member failure); a fixed-size pool
fed from a Queue is `Stream::fromQueue(queue).mapEffect(work, { concurrency: 8 })`
instead. Queues and hubs are explicitly
application-owned; shut them down at their lifetime boundary. `fromQueue` owns
no Queue; `fromPubSub` owns only its per-consumer subscription. Their shutdown
becomes normal Stream completion.

## API details

Check the installed version before using newer operators. The
[public API inventory](https://github.com/tonyjunkes/bx-effect/blob/main/docs/public-api.md)
is the supported surface; `models.effect.internal` and cross-class interpreter
methods are private implementation details. For version-specific behavior, use
the corresponding release tag instead of `main` in these documentation URLs.

- [Coming from Effect](https://github.com/tonyjunkes/bx-effect/blob/main/docs/coming-from-effect.md) and [migrating from 1.x](https://github.com/tonyjunkes/bx-effect/blob/main/docs/migrating-to-2.0.md): shared names, intentional differences, and upgrade steps.
- [Error model](https://github.com/tonyjunkes/bx-effect/blob/main/docs/error-model.md): recovery and failure channels.
- [Resources](https://github.com/tonyjunkes/bx-effect/blob/main/docs/resources.md) and [Layers](https://github.com/tonyjunkes/bx-effect/blob/main/docs/services-and-layers.md): provisioning placement and ownership.
- [Concurrency](https://github.com/tonyjunkes/bx-effect/blob/main/docs/concurrency.md), [schedules](https://github.com/tonyjunkes/bx-effect/blob/main/docs/schedules.md), and [Streams](https://github.com/tonyjunkes/bx-effect/blob/main/docs/streams.md): advanced operators and coordination.
- [Native integrations](https://github.com/tonyjunkes/bx-effect/blob/main/docs/native-integrations.md): HTTP, JDBC transactions, caching, logging, and framework recipes.

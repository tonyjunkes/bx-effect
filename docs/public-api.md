# Public API Inventory

This page is the compatibility boundary for BX Effect `2.x`. Import every
public class through the activated module mapping:

```boxlang
import models.effect.Effect@bxeffect;
```

The supported API is the inventory below. Interpreter, cursor, and coordination
methods used between module classes, and classes under `models.effect.internal`,
are implementation details even when BoxLang permits calling them directly.
Examples include `Cause.asCleanup` and `Cause.cleanupToken`, `Fiber.withTerminationFuture`,
`Fiber.completionFuture`, `Fiber.terminationFuture`, `Scope.runRoot`, and `Scope.isAdmitting`.

Upgrading from 1.x? See the [migration guide](migrating-to-2.0.md). For names
shared with Effect 4, the intentional differences, and native replacements, see
[Coming from Effect](coming-from-effect.md).

## Effect values and outcomes

| Class and import | Supported surface | Evaluation and failure behavior |
| --- | --- | --- |
| `models.effect.Effect@bxeffect` | Constructors: `succeed`, `fail`, `failCause`, `die`, `sync`, `try`, `suspend`, `fromAttempt`, `fromResult`, `fromExit`, `service`, `serviceOption`, `acquireRelease`, `acquireUseRelease`, `scoped`, `scope`, `fromBoxFuture`, `tryBoxFuture`, `all`, `forEach`, `race`, `raceAll`, `raceFirst`, `firstSuccessOf`, `sleep`. Operators: `map`, `flatMap`, `tap`, `tapError`, `tapCause`, `exit`, `zip`, `zipWith`, `as`, `asVoid`, `foldCause`, `catchCause`, `catchAll`, `mapError`, `catchIf`, `catchTag`, `catchTags`, `orElse`, `filterOrFail`, `ensuring`, `onExit`, `onInterrupt`, `fork`, `forkIn`, `forkDetach`, `result`, `ignore`, `retryOrElse`, `catchDefect`, `retry`, `repeat`, `timeout`, `timeoutOption`, `cached`, `provide`, `provideService`. Boundaries: `runSync`, `runSyncExit`, `runFuture`, `runFutureExit`, `runFork`. | Constructors and operators are lazy except validation of invalid options. `fail` is expected failure; thrown user code is a defect; Fiber cancellation is interruption. Typed recovery (`catchAll`, `catchIf`, `catchTag`, `catchTags`, `orElse`, `tapError`, `retry`) handles the first primary `Fail` of a Cause with no `Die` and no retained cleanup failure; any other Cause propagates unchanged and a pending interruption of the running Fiber still applies. `mapError` maps every `Fail` in place. `result`, `ignore`, and `retryOrElse` compose that rule (`result` succeeds with a `Result`, `ignore` with null, `retryOrElse` hands the final failure to its fallback), and `catchDefect` handles the first `Die` of a Cause without a retained cleanup failure; see [error-model](error-model.md#recovery-operators). `catchCause`/`tapCause` see the complete Cause. `race` and `raceAll` resolve with the first success, interrupt and await the other contenders, and fail with a parallel Cause in input order when none succeeds; `raceFirst` resolves with the first completion; `firstSuccessOf` runs alternatives sequentially as `orElse` fallbacks under the typed recovery rule, never runs an alternative after a success, and fails with the last alternative's Cause, see [concurrency](concurrency.md#racing-and-fallbacks). `timeoutOption` and `serviceOption` report absence with a native Attempt. A BoxLang Attempt cannot hold null, so `timeoutOption` reports a null success as an empty Attempt, the same as a timeout, and `serviceOption` reports a service bound to null as absent; when a null success matters, use `timeout( duration ).catchTag( "TimeoutError", ... )` instead, see [schedules](schedules.md). `onInterrupt` runs cleanup only for interruption. `cached` is an in-run memo that complements BoxCache: it succeeds with an Effect that runs the source at most once per run that uses it and replays its Exit to that run's callers, with no TTL, key or cross-run storage; another run executes the source afresh. The shared execution belongs to the Scope current when `cached()` runs, or to the root Scope of another run that uses it, see [concurrency](concurrency.md#cached). |
| `models.effect.Cause@bxeffect` | `fail`, `die`, `interrupt`, `sequential`, `parallel`; `kind`, `error`, `defect`, `fiberId`, `left`, `right`, `isFailure`, `isDefect`, `isInterrupted`, `failures`, `defects`, `reasons`, `isCleanup`, `hasCleanup`, `mapFailures`, `pretty`. | Immutable complete failure tree. Cause construction is eager value construction and runs no Effects. `reasons` returns the `Fail`, `Die`, and `Interrupt` leaves in left-to-right order. Leaves retained from cleanup report `isCleanup`; only the runtime marks them. The mark never changes `kind`, tree shape, `failures`, or `defects`, and survives `mapFailures` (and so `mapError`) and composition, so a mapped cleanup failure stays owned and reported once. |
| `models.effect.Exit@bxeffect` | `success`, `failure`; `isSuccess`, `isFailure`, `value`, `cause`, `match`. | Immutable complete Effect outcome. |
| `models.effect.Result@bxeffect` | `success`, `failure`, `fromAttempt`; `isSuccess`, `isFailure`, `value`, `error`, `map`, `flatMap`, `mapError`, `match`, `toAttempt`. | Immutable pure value with success or expected failure only. It does not represent defects or interruption. |

`Effect::all` and `Effect::forEach` accept `concurrency` and `mode` (`failFast`
or `accumulate`); `forEach` additionally accepts `discard`. Both default to
`concurrency: 1`, which runs items in order in the current interpreter without
per-item child Fibers. An integer above 1 or `"unbounded"` opts into child
Fibers. Accumulation waits for all selected work and retains Causes in input
order.

`Effect.provide(provisioning, options)` accepts a Context or Layer. A Layer
provide reuses enclosing builds, builds the rest privately, and releases them
when the program exits; sibling provides build separately. Option `local: true`
(Layers only) ignores enclosing builds. See
[services and Layers](services-and-layers.md#layer-sharing).

`Effect::scoped(program)` runs within a fresh local Scope and Layer memo.
Children and acquired resources finish before following work or outer recovery.
Bindings inherited from an outer Scope keep their original lifetime. See
[resource safety](resources.md) for nesting and provisioning placement.

`Effect::scope()` succeeds with the current Scope. `program.forkIn(targetScope)`
forks a child admitted to that Scope, which interrupts and awaits it before its
own finalizers; a closing or closed Scope yields an already-interrupted Fiber.
A target that is not a Scope throws `bxeffect.InvalidScopeException` at
construction. See [forking into an outer Scope](resources.md#forking-into-an-outer-scope).

`program.forkDetach()` forks a Fiber that the current Scope does not own. It
inherits the Context and starts with its own Scope and Layer memo, so it never
reuses a build from the region that forked it. Under `EffectRuntime` it outlives
the run and the application must interrupt it. Under `ManagedRuntime` it is
registered with the active runs that `close` and `closeFuture` interrupt and
await before releasing managed services; a closing or closed runtime yields an
already-interrupted Fiber. See
[application-lived background work](managed-runtime.md#application-lived-background-work).

## Runtime, resources, and concurrency

| Class and import | Supported surface | Ownership contract |
| --- | --- | --- |
| `models.effect.EffectRuntime@bxeffect` | Constructor options `executor`, `clock`, `observer`; `runSync`, `runSyncExit`, `runFuture`, `runFutureExit`, `runFork`, `executor`, `clock`. | One root Scope and Layer memo per run; `Effect::scoped` adds local lifetimes with their own memo, and each Layer provide forks the current memo. Runtime owns no executor or Clock lifecycle. |
| `models.effect.ManagedRuntime@bxeffect` | `make(layer, options)`; `runSync`, `runSyncExit`, `runFuture`, `runFutureExit`, `runFork`, `close`, `closeFuture`, `isClosed`. | Lazily builds and privately reuses one Layer; each run forks its memo, so run provides reuse application builds. `close` interrupts active runs and Fibers detached with `forkDetach`, waits for their finalization, then releases managed services once. Runs after closing starts fail with tagged `ManagedRuntimeClosed`. |
| `models.effect.Scope@bxeffect` | `addFinalizer`, `addRelease`, `addChild`, `interruptChildren`, `close`, `isClosed`. | Advanced primitive created by the runtime for each run and by `Effect::scoped`. Applications obtain the current one with `Effect::scope()` to target `forkIn`; custom integrations and tests may construct one directly. Finalizers are idempotent LIFO entries. Applications should register cleanup with `acquireRelease`; see [resources](resources.md#the-scope-class). |
| `models.effect.Fiber@bxeffect` | `await`, `join`, `poll`, `interrupt`, `isDone`, `id`. | Returned by `runFork`, `fork`, `forkIn`, `forkDetach`, and `FiberSet.run`. Interruption is best effort; `await` preserves an `Exit`, while `join` throws on failure. |
| `models.effect.Deferred@bxeffect` | `make`; `await`, `complete`, `succeed`, `fail`, `die`, `interrupt`, `poll`, `isDone`. | Mutable one-shot coordination value backed by one BoxFuture. Operations are lazy Effects except inspection. |
| `models.effect.Semaphore@bxeffect` | `make`; `acquire`, `release`, `withPermit`, `availablePermits`. | Mutable JDK permit source. Prefer `withPermit` for scoped release. |
| `models.effect.Ref@bxeffect` | `make( initial )` returns an Effect of a Ref; `get`, `set`, `getAndSet`, `update`, `getAndUpdate`, `updateAndGet`, `modify`. | Mutable shared cell stored in a private JDK `AtomicReference`. Updates are lazy Effects using atomic compare-and-set, so update functions may run more than once and must be pure. `modify` returns `[ result, next ]`. Treat stored values as immutable. |
| `models.effect.SynchronizedRef@bxeffect` | `make( initial )`; every Ref operation plus `updateEffect`, `modifyEffect`, `getAndUpdateEffect`, `updateAndGetEffect`. | Ref whose writes (including plain `set` and `update`) share one interruptible Semaphore permit; `get` never waits. Each update, plain or effectful, runs exactly once inside the permit, and its write is stored in the same uninterruptible step that returns the permit. A failed, defective, or interrupted update leaves the value unchanged; a stored write is never followed by another step of the update. |
| `models.effect.FiberSet@bxeffect` | `make()` returns an Effect of a set owned by the current Scope; `run`, `join`, `awaitEmpty`, `clear`, `size`. | Members are children of the owning Scope, which interrupts and awaits them before its finalizers; `run` after the Scope stops admitting returns an interrupted, untracked Fiber. Finished members remove themselves, and a member's Fiber completes only after it has left the set. `join` is fail-fast, as in Effect 4: it fails with the first member's expected failure or defect without waiting for the rest, or succeeds once the set is empty; the first join claims that member's cleanup failure, so the Scope does not report it again. `clear` forgets the stored failure; members it stops never become join failures. Operations are lazy and waits are interruptible. See [concurrency](concurrency.md#fiberset). |
| `models.effect.Queue@bxeffect` | `bounded`, `unbounded`; `offer`, `take`, `poll`, `shutdown`, `isShutdown`, `size`. | Mutable application-owned FIFO. Shutdown drains buffered values, then `take`/`offer` fail with tagged `QueueShutdown`. |
| `models.effect.PubSub@bxeffect` | `bounded`, `unbounded`; `publish`, `subscribe`, `withSubscription`, `shutdown`, `isShutdown`, `capacity`, `subscriberCount`. | Mutable application-owned broadcast hub. Bounded publish waits for the slowest active subscriber. |
| `models.effect.PubSubSubscription@bxeffect` | `take`, `poll`, `unsubscribe`, `isShutdown`. | Returned by PubSub. Ownership is explicit; prefer `withSubscription` unless handing ownership to Stream. |

`Effect::tryBoxFuture(try, catch)` lazily maps ordinary factory exceptions and
native future rejections into expected errors. The mapper defaults to retaining
the operation exception, without native completion wrappers. Mapper exceptions
and invalid factory returns are defects; cancellation remains interruption.
`fromBoxFuture` retains its ordinary-rejection-as-defect behavior.

All async boundaries return native BoxLang `BoxFuture` values. BX Effect never
creates or owns an executor pool.

## Context, Layer, time, and recurrence

| Class and import | Supported surface | Contract |
| --- | --- | --- |
| `models.effect.context.ServiceTag@bxeffect` | `of`, `key`, `equals`, `hashCode`, `toString`. | Stable service identity. |
| `models.effect.context.Context@bxeffect` | `empty`, `add`, `get`, `has`, `merge`. | Immutable service map. Missing tags are `bxeffect.context.MissingServiceException` defects with deterministic diagnostics. |
| `models.effect.context.Layer@bxeffect` | `succeed`, `effect`, `scoped`, `merge`, `fresh`; `build`, `provide(program, options)`. | Ordered service recipe. Builders are lazy. Each provide forks the memo: it reuses enclosing builds, builds the rest privately, and releases them when the provided program exits. `fresh` always rebuilds its Layer and subtree; option `local: true` ignores enclosing builds. |
| `models.effect.Clock@bxeffect` | `now`, `sleep`. | Live runtime Clock. `sleep` returns a native BoxFuture. |
| `models.effect.testing.TestClock@bxeffect` | `sleep`, `advance`, `now`, `pendingCount`. | Published deterministic test support with no TestBox dependency. |
| `models.effect.Schedule@bxeffect` | `recurs`, `spaced`, `fixed`, `exponential`, `during`, `cron`, `and`, `or`, `whileInput`, `untilInput`, `maxDelay`, `upTo`, `addDelay`, `jittered`, `coerce`, `next`. | Immutable retry/repeat decision policy; `maxDelay` bounds each wait, while `during`/`upTo` bound total elapsed Clock time before another attempt starts (they never interrupt a running one; `timeout` does). `addDelay( fn )` adds `fn( recurrence, value )` milliseconds to each wait, clamped at zero. `next( recurrence, value, scheduledAt, nowMillis, startedAt )` takes an optional `startedAt` that defaults to `nowMillis`. `cron( expression, timezone )` computes each wait from BoxLang's native `CronExpression` against the runtime Clock, rejects a bad expression or zone when built, and stops when no fire time exists within the native horizon. It registers no job; the BoxLang Scheduler still owns recurring jobs. |

## Streams and observability

| Class and import | Supported surface | Contract |
| --- | --- | --- |
| `models.effect.Stream@bxeffect` | Constructors: `empty`, `succeed`, `fail`, `fromArray`, `fromEffect`, `suspend`, `unfoldEffect`, `acquireRelease`, `fromQueue`, `fromPubSub`, `mergeAll`. Operators: `map`, `mapEffect`, `filter`, `tap`, `take`, `takeWhile`, `scan`, `grouped`, `drop`, `concat`, `merge`, `flatMap`, `catchAll`, `catchCause`, `ensuring`, `provide`. Consumers: `runCollect`, `runForEach`, `runFold`, `runDrain`. | Immutable reusable description. Every consumer opens a fresh demand-driven cursor and closes it on every exit. End-of-stream is empty native `Attempt`, never failure. `catchAll` follows the Effect typed recovery rule. |
| `models.effect.observability.LoggingObserver@bxeffect` | `make(loggerOrName, levels)`; `onEvent`. | Optional diagnostic adapter for an existing logger object or named `writeLog` target. It configures and owns nothing; all adapter failures are contained. |

`Stream.mapEffect(mapper, options)` accepts positive whole `concurrency` (default
`1`) and boolean `unordered` (default `false`). Concurrent output is ordered by
default and bounds running plus completed-undelivered mappings to `concurrency`.
Each concurrent mapper has a local Scope; the consumer awaits admitted work and
source cleanup on every exit. Concurrency one keeps the sequential path. See
[Streams](streams.md#bounded-concurrent-mapping) for demand and failure details.

`Stream::mergeAll(streams, options)` and `stream.merge(other)` fan in
independent sources, preserving each source's order and interleaving by
arrival. `concurrency` (positive whole, default the number of sources) limits
active sources; running pulls plus delivered values awaiting the next demand
stay within it. The first source failure to complete fails the merged Stream
after every opened source closes. See [Streams](streams.md#merging-pull-based-sources).

## Compatibility policy for 2.x

BX Effect follows semantic versioning for the supported surface above:

- patch releases preserve this inventory and documented semantics;
- minor releases add compatible capabilities; breaking changes require a major
  release and must be called out in the changelog and migration notes. The 2.0
  changes are in the [migration guide](migrating-to-2.0.md);
- additions require focused failure-channel, laziness, Context, and cleanup
  tests as applicable; and
- removal, renaming, changed defaults, changed error tags, new eager work, or a
  changed ownership boundary is a compatibility change even when BoxLang types
  still compile.

Before changing public API, update this inventory, the relevant guide and
examples, and focused TestBox specs. Verify minimum-runtime compatibility
separately when parser-facing or platform behavior changes.

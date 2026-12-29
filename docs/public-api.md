# Public API inventory

This is the supported BX Effect 3.x surface. See the [3.0 migration note](migrating-to-3.0.md)
for changed calls and lifetimes. Import classes from the activated module.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.context.Layer@bxeffect;
```

Use `::` for static calls and `.` for instance methods. Effects, Streams,
Schedules, Contexts, Layers and outcome values are immutable. Work starts
at a runtime boundary. BoxLang still evaluates argument expressions, and
options can be validated when a description is built.

## Describe work

Import `models.effect.Effect@bxeffect`. These are static methods.

| Task | Call |
| --- | --- |
| Describe a known outcome | `succeed(value)`, `fail(error)`, `die(defect)`, `failCause(cause)` |
| Defer native work | `sync(thunk)` treats a thrown exception as a defect. `try(try: thunk, catch: mapper)` maps it to an expected failure. `suspend(thunk)` defers producing an Effect. |
| Use an existing value | `fromAttempt(attempt, onEmpty)` calls a zero-argument error factory on absence. `fromResult(result)` and `fromExit(exit)` restore the corresponding channels. |
| Start a native BoxFuture lazily | `fromBoxFuture(factory)` treats rejection as a defect. `tryBoxFuture(try: factory, catch: mapper)` maps ordinary factory errors and rejections. Both preserve cancellation as interruption. |
| Look up a service | `service(tag)` requires a binding. `serviceOption(tag)` yields a native Attempt. |
| Own resources | `acquireRelease(acquire, release)`, `acquireUseRelease(acquire, use, release)`, `scoped(program)`, `scope()` |
| Run a collection | `all(effects, options)`, `forEach(values, mapper, options)` |
| Select the first success | `race(a, b)`, `raceAll(programs)` concurrently or `firstSuccessOf(programs)` sequentially |
| Select the first completion | `raceFirst(a, b)`, `raceAllFirst(programs)` |
| Wait on the runtime clock | `sleep(duration, unit)` |

Both `try` constructors default to keeping the operation exception. A throwing
mapper or invalid future return is a defect. See [errors](error-model.md).

### Chain Effects

| Task | Instance methods |
| --- | --- |
| Transform success | `map(fn)`, `as(value)`, `asVoid()` (null), `filterOrFail(predicate, onFalse)` |
| Run another Effect on success | `flatMap(fn)` uses the value. `andThen(nextEffect)` ignores it. `tap(fn)` keeps it if observation succeeds. |
| Sequence two Effects | `zip(other)` returns the pair. `zipWith(other, combine)` returns their combined value. |
| Recover expected errors | `catchAll(handler)`, `catchIf(predicate, handler)`, `catchTag(tag, handler)`, `catchTags(handlers)`, `orElse(fallback)` |
| Inspect or transform failures | `tapError(handler)`, `tapCause(handler)`, `mapError(fn)`, `catchDefect(handler)`, `catchCause(handler)`, `foldCause(onFailure, onSuccess)` |
| Return an outcome | `exit()` captures the full Exit. `result()` captures success or expected failure. `ignore()` discards either and returns null. |
| Clean up | `ensuring(cleanup)`, `onExit(handler)`, `onInterrupt(cleanup)` |
| Choose services | `provide(context)`, `provideService(tag, service)`, `provide(layer, options)` |
| Start a child | `fork()` uses the current Scope. `forkIn(targetScope)` uses the target owner. |
| Share work | `cached()` yields an Effect that shares an execution and replays its Exit within each run. |
| Control timing | `retry(policy)`, `retryOrElse(policy, fallback)`, `repeat(policy)`, `timeout(duration, unit)`, `timeoutOption(duration, unit)` |

[Typed recovery](error-model.md#typed-recovery) acts on the first primary
Fail only when there is no defect or retained cleanup failure. A pending
interruption still applies. `mapError` maps every Fail in place. `catchDefect`
handles the first defect unless cleanup failed. `catchCause`, `tapCause` and
`foldCause` see the full Cause.

### Collections and races

`all` takes an array or named struct of Effects and preserves the input shape,
keys and order observed at construction. `forEach` takes an array and calls
`mapper(value, index)` lazily with a one-based index. Only `forEach` accepts
`discard: true` to omit collected values. Both accept these options.

| Option | Behavior |
| --- | --- |
| `concurrency` | Default `1` runs sequentially. A higher positive integer or `"unbounded"` starts child Fibers. |
| `mode: "failFast"` | Default. Stop admission on failure, interrupt and await unfinished siblings. |
| `mode: "accumulate"` | Wait for all selected work and combine Causes in input order. |
| `mode: "result"` | Keep per-item Results for success and the first failure of a purely expected Cause. A Cause containing interruption, a defect or a cleanup failure propagates intact. |

Concurrent races interrupt and await losers and retain cleanup failures.
If no contender succeeds, a success race combines Causes in input order.
`firstSuccessOf` follows typed recovery and keeps the last failure when
alternatives run out. See [racing and fallbacks](concurrency.md#racing-and-fallbacks).

## Outcomes

| Import | Static methods | Instance methods |
| --- | --- | --- |
| `models.effect.Result@bxeffect` | `success`, `failure`, `fromAttempt` | `isSuccess`, `isFailure`, `value`, `error`, `map`, `flatMap`, `mapError`, `match`, `toAttempt` |
| `models.effect.Exit@bxeffect` | `success`, `failure` | `isSuccess`, `isFailure`, `value`, `cause`, `match` |
| `models.effect.Cause@bxeffect` | `fail`, `die`, `interrupt`, `sequential`, `parallel` | `kind`, `error`, `defect`, `fiberId`, `left`, `right`, `isFailure`, `isDefect`, `isInterrupted`, `failures`, `defects`, `reasons`, `isCleanup`, `hasCleanup`, `mapFailures`, `pretty` |

`match(onSuccess, onFailure)` passes an expected error for Result and a
complete Cause for Exit. `reasons()` returns Fail, Die and Interrupt leaves
from left to right. `mapFailures` preserves tree shape and cleanup marks.
Use native Attempt for absence. It cannot hold a null success.

## Execution

The same five methods are static on Effect and available on both runtime
instances. Each takes one program and starts a run with its own root Scope.

| Method | Result |
| --- | --- |
| `runSync` | Value or thrown `bxeffect.EffectFailureException` |
| `runSyncExit` | Exit |
| `runFuture` | Native BoxFuture of a value, exceptional on failure |
| `runFutureExit` | Native BoxFuture of an Exit |
| `runFork` | Fiber |

- `models.effect.EffectRuntime@bxeffect` supports `new EffectRuntime(options)`,
  the five runners, `executor()` and `clock()`. Options are `executor`, `clock`
  and `observer`. An [observer](observability.md) receives `(eventName, details)`
  directly or through `onEvent`. Events share a `runId` across child Fibers,
  identify waits by `instruction` and report elapsed time in `durationMs`.
  The module setting `defaultExecutor` defaults to `io-tasks`.
  BoxLang owns the executor.
- `models.effect.ManagedRuntime@bxeffect` supports `make(layer, options)`,
  the five runners, `close()`, `closeFuture()` and `isClosed()`. A
  [ManagedRuntime](managed-runtime.md) shares a lazy application Layer.
  Closing rejects submissions with `ManagedRuntimeClosed`, interrupts and
  awaits runs, then releases services once. Inspect the Exit from `close`
  or the BoxFuture of that Exit from `closeFuture`.

### Fibers and Scopes

`models.effect.Fiber@bxeffect` represents running work.

| Intent | Lazy Effect | Blocking call |
| --- | --- | --- |
| Continue with the value | `join()` propagates the Cause | `joinSync()` throws on failure |
| Inspect the Exit | `await()` | `awaitSync()` |
| Request interruption and return the Exit after finalization | `interrupt()` | `interruptSync()` |

All six waits include finalization. `requestInterrupt()` signals cancellation
immediately. `id()`, `isDone()` and `poll()` are immediate. During cleanup,
`isDone()` can be true and `poll()` can show interruption. Once available,
the terminal Exit takes precedence in the Attempt returned by `poll()`.
`awaitTermination()` blocks through finalization without requesting cancellation.
See the [Fiber guide](concurrency.md#work-with-a-fiber).

`models.effect.Scope@bxeffect` is the lifetime handle obtained with
`Effect::scope()` for `forkIn`. Use `isClosed()` to inspect its state.
Across lifetimes, `forkIn`, FiberSet members and shared `cached()` work
use the target's service bindings and Layer builds.
A closing Scope rejects new children with an
interrupted Fiber, interrupts and awaits admitted children, then runs
[finalizers](resources.md) once in reverse order. Construction, registration
and shutdown are runtime responsibilities.

## Services

| Import | Supported calls |
| --- | --- |
| `models.effect.context.ServiceTag@bxeffect` | `of(key)`, then `key`, `equals`, `hashCode`, `toString` |
| `models.effect.context.Context@bxeffect` | `empty()`, then `add`, `get`, `has`, `merge` |
| `models.effect.context.Layer@bxeffect` | `succeed(tag, value)`, `effect(tag, program)`, `merge(layers)`, `fresh(layer)` |

Supplying a Context or service changes bindings only. A [Layer](services-and-layers.md)
owns the provided workflow. Ordinary children and local resources finish
before owned services close. Nested provides reuse enclosing builds, siblings
build separately and `{ local: true }` ignores enclosing builds. `fresh`
rebuilds the subtree on each provision. Missing required services are defects.

## Coordination

| Import | Supported calls and purpose |
| --- | --- |
| `models.effect.Deferred@bxeffect` | `make`, then `await`, `complete`, `succeed`, `fail`, `die`, `interrupt`, `poll`, `isDone`. Complete a signal once. Each waiter cancels independently. |
| `models.effect.Semaphore@bxeffect` | `make`, then `acquire`, `release`, `withPermit`, `availablePermits`. Bracket access with `withPermit` for release on every exit. |
| `models.effect.Ref@bxeffect` | `make`, then `get`, `set`, `getAndSet`, `update`, `getAndUpdate`, `updateAndGet`, `modify`. Atomic updates may retry. Keep callbacks pure. |
| `models.effect.SynchronizedRef@bxeffect` | All Ref operations plus `updateEffect`, `modifyEffect`, `getAndUpdateEffect`, `updateAndGetEffect`. Serialize writes and execute each admitted update once. |
| `models.effect.FiberSet@bxeffect` | `make`, then `run`, `join`, `awaitEmpty`, `clear`, `size`. Supervise changing membership under the creating Scope. |
| `models.effect.Queue@bxeffect` | `bounded`, `unbounded`, then `offer`, `take`, `poll`, `shutdown`, `isShutdown`, `size`. Drain accepted items after shutdown, then report `QueueShutdown`. |
| `models.effect.PubSub@bxeffect` | `bounded`, `unbounded`, then `publish`, `subscribe`, `withSubscription`, `shutdown`, `isShutdown`, `capacity`, `subscriberCount`. Broadcast to active subscribers. Shutdown reports `PubSubShutdown`. |
| `models.effect.PubSubSubscription@bxeffect` | `take`, `poll`, `unsubscribe`, `isShutdown`. Release independently of the hub. An unsubscribed reader sees `SubscriptionShutdown`. |

Ref, SynchronizedRef and FiberSet factories return Effects. The other factories
above allocate immediately. See [coordination examples](concurrency.md#deferred).

## Time and diagnostics

| Import | Supported calls |
| --- | --- |
| `models.effect.Schedule@bxeffect` | Static `recurs`, `spaced`, `fixed`, `exponential`, `during`, `cron`, `coerce`. Methods `and`, `or`, `whileInput`, `untilInput`, `maxDelay`, `upTo`, `addDelay`, `jittered`, `next`. |
| `models.effect.Clock@bxeffect` | `now`, `sleep` (native BoxFuture) |
| `models.effect.testing.TestClock@bxeffect` | `now`, `sleep`, `advance`, `pendingCount` |
| `models.effect.observability.LoggingObserver@bxeffect` | `make(loggerOrName, levels)`, then `onEvent`. Log [event metadata](observability.md) through an existing logger or named target. |

Durations default to milliseconds. [Schedules](schedules.md) control attempts
within a run. `cron` uses the native CronExpression without registering a job.
`next(recurrence, value, scheduledAt, nowMillis, startedAt)` defaults
`startedAt` to `nowMillis`. A [budgeted decision](schedules.md#total-time-budgets)
includes a `deadline` in Clock milliseconds. Retry and repeat check the final
delay and the actual wake time against it. A timeout requests cooperative
interruption and awaits cleanup. `timeout` reports
`{ _tag: "TimeoutError", duration, unit }`. `timeoutOption` returns an empty
Attempt on timeout or null success.

## Streams

Import `models.effect.Stream@bxeffect`. Each consumer returns an Effect that
opens a fresh cursor and closes it on every exit.

| Task | Supported calls |
| --- | --- |
| Create a source (static) | `empty`, `succeed`, `fail`, `fromArray`, `fromEffect`, `suspend`, `unfoldEffect`, `acquireRelease`, `fromQueue`, `fromPubSub`, `mergeAll` |
| Transform and combine | `map`, `mapEffect`, `filter`, `tap`, `take`, `takeWhile`, `scan`, `grouped`, `groupedWithin`, `drop`, `concat`, `merge`, `flatMap` |
| Recover and manage lifetimes | `catchAll`, `catchCause`, `ensuring`, `provide` |
| Consume | `runCollect`, `runForEach`, `runFold`, `runDrain` |

`mapEffect` defaults to `{ concurrency: 1, unordered: false }`. Concurrent
mapping counts running work and completed results waiting for delivery.
`mergeAll` defaults to all sources active and accepts a positive `concurrency`
limit. `groupedWithin(size, duration, unit)` starts timing at the first item.
`provide(layer)` keeps one lifetime through source close per consumption.
See [Streams](streams.md).

## Compatibility policy for 3.x

Patch releases preserve this inventory and its documented behavior. Minor
releases may add compatible capabilities. Removals, renames and changes to
defaults, error tags, laziness or ownership require a major release and a
[changelog](../CHANGELOG.md) entry. Unlisted methods, raw builders and
`models.effect.internal` are implementation details.

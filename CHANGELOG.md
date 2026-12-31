# Changelog

All notable changes to BX Effect are documented here.

## 3.0.0

Read the [migration guide](docs/migrating-to-3.0.md) before upgrading. BX Effect
now requires BoxLang 1.20.1 or later and Java 21 or later.

- Fiber `join()`, `await()` and `interrupt()` return lazy Effects. Use the
  `Sync` variants at blocking boundaries. Start application workers with
  `ManagedRuntime.runFork()` in place of `forkDetach()`.
- A provided Layer outlives its workflow's children and local resources.
  Streams share one provision per consumption. Use `Layer::effect` in place
  of `Layer::scoped`.
- Use `andThen` to sequence independent steps, named Effects with `all`, and
  result mode to keep per-item expected failures. Pair races take two Effects.
  Use `raceAll` or `raceAllFirst` for collections.
- Retry budgets limit new attempts. `groupedWithin` batches Stream items by
  size or time. Runtime diagnostics include run identifiers, timings and waits.
- Building and running Effects is faster: typical requests take 20-50% less
  time than in 2.0, and Streams that run an Effect per value less than half.

## 2.0.0 - 11-28-2026

BX Effect 2.0 changes typed recovery, racing, `all`'s default and Layer sharing,
and adds capabilities that complement BoxLang. The 1.x `race`, `firstSuccessOf`
and `all` behaviours stay available under other names. Read the
[migration guide](docs/migrating-to-2.0.md) before upgrading.

### Breaking changes

- **Typed recovery.** `catchAll`, `catchIf`, `catchTag`, `catchTags`, `orElse` and
  `Stream.catchAll` now handle the first primary expected failure of a Cause
  that holds no defect and no retained cleanup failure, so failures accumulated
  by `all( ..., { mode: "accumulate" } )` and a `Fail` next to an `Interrupt` are
  recoverable. The tag operators test only that first failure. A Cause that
  holds a defect, a retained cleanup failure, or only interruptions propagates
  unchanged. This includes a Cause that is only a retained cleanup failure, such
  as a failed release after a successful body, which 1.x `catchAll` handled and
  discarded; use `catchCause` to handle it deliberately.
- **`tapError`, `retry` and `mapError`.** `tapError` observes the first failure
  and re-emits the original Cause. `retry` retries `Fail` plus `Interrupt` and
  accumulated Causes, and its final Cause is the first `Fail` alone. `mapError`
  maps every failure, primary and cleanup, in place. Recovery never clears a
  pending interruption of the running Fiber.
- **Racing.** `race` and `raceAll` resolve with the first success and fail with a
  parallel Cause in input order only when every contender fails. The 1.x `race`,
  which resolved with the first completion, is now `raceFirst`. `firstSuccessOf`
  runs its alternatives one after another and fails with the last alternative's
  Cause, stopping at a defect, an interruption or a failed cleanup; the 1.x
  concurrent behaviour is `race` or `raceAll`. `raceAll` throws
  `bxeffect.EmptyRaceAllException` and `raceFirst` throws
  `bxeffect.EmptyRaceFirstException` for an empty array.
- **`Effect::all` is sequential by default.** It defaults to `concurrency: 1`
  with no child Fibers, like `forEach`. Pass `concurrency: "unbounded"` for the
  1.x behaviour. Branches that wait on each other, such as a Deferred completed
  by a later branch, hang without it.
- **Layer memo forking.** Each `provide` forks the memo: it reuses builds of
  enclosing provides, local Scopes and the runtime, sibling provides build
  separately, and a provide releases its own builds when its program exits.
  Provide a Layer once at the outer level to share it. `provide( layer, { local: true } )`
  and `Layer::fresh( layer )` rebuild. ManagedRuntime still builds its application
  Layer once.

### Added

- `Cause.reasons()` flattens a Cause into its `Fail`, `Die` and `Interrupt` leaves
  in order. Every site that retains a cleanup failure marks it, readable through
  `isCleanup()` on a leaf and `hasCleanup()` on a Cause. Only the runtime sets
  the mark, which changes no `kind()`, tree shape, `failures()` or `defects()`
  and survives `mapError`.
- `Effect.result()`, `ignore()`, `retryOrElse( policy, fallback )` and
  `catchDefect( handler )`, built on the typed recovery rule.
- `Effect.timeoutOption( duration, unit )`, `Effect.onInterrupt( cleanup )` and
  `Effect::serviceOption( tag )`.
- `Effect::raceAll( effects )` and `Effect::raceFirst( effects )`.
- `Layer::fresh( layer )` and the `local` option of `provide`.
- `Schedule::during( duration, unit )`, `upTo( duration, unit )` and
  `addDelay( fn )`, with an optional `startedAt` argument on `next`. Budgets read
  the runtime Clock, so `TestClock` makes them deterministic.
- `Schedule::cron( expression, timezone )`, which computes in-run delays through
  BoxLang's native `CronExpression`. The BoxLang Scheduler still owns recurring jobs.
- `Ref` and `SynchronizedRef`, backed by private JDK atomics, with every
  SynchronizedRef write serialised through one interruptible permit and stored
  only when its update succeeds.
- `Effect::scope()` and `forkIn( scope )` for Fibers owned by a chosen Scope.
- `forkDetach()` for Fibers the current Scope does not own. Under ManagedRuntime,
  detached Fibers register with its active runs, so `close` interrupts and awaits
  them before releasing managed services.
- `FiberSet` for workers started over time and owned by one Scope.
- `Stream.merge( other )` and `Stream::mergeAll( streams, { concurrency } )`, with
  the same bounded admission as concurrent `mapEffect`.
- `Effect.cached()`, a per-run memo that complements BoxCache: each run that
  uses it executes the source once.
- A metrics observer example at `examples/observability/MetricsObserver.bx`.
- The [migration guide](docs/migrating-to-2.0.md). The public API inventory,
  guides, README and portable `SKILL.md` describe 2.0, and the doc-snippet check
  parses every fenced example.

### Maintenance

- Reorganise the specs by contract, remove dead scaffolding and test hygiene
  issues, consolidate CI, and check documentation snippets and source conventions
  in the default suite. Develop against BoxLang 1.20.0; the supported runtime is
  unchanged: BoxLang 1.18.0 and later with Java 21+.

## 1.4.0 - 11-16-2026

- Add lazy `Effect::tryBoxFuture(try:, catch:)` for native asynchronous operations
  with expected errors. Native cancellation stays interruption; mapper failures
  and invalid future returns remain defects.
- Add bounded `Stream.mapEffect(mapper, { concurrency: N })`, with input-order
  delivery by default and optional `unordered: true`. Admission includes completed
  waiting values; early termination awaits mapper cleanup before source release.
- Correct external future cancellation, Queue notification handoff after a
  signaled waiter is interrupted, live Clock aliases/fractional delays, and
  managed shutdown cleanup retention and cancellation isolation.
- Give concurrent mapper cleanup one owner when upstream failure races queued
  delivery, retaining each release failure once. Keep resources acquired by
  upstream pulls alive until mapper shutdown and cleanup finish.
- Reuse the completed managed Layer build and one measured collection completion
  strategy. Preserve sequential Stream and collection fast paths.
- Add native HTTP, file, and Scheduler acceptance examples; replace assumed race
  ordering with explicit synchronization and strengthen cleanup assertions.
- Develop and verify against stable BoxLang 1.19.0 and TestBox 7.2.2+23 while
  retaining BoxLang 1.18.0 support. Prepare pinned framework sources with the
  selected runtime and check Windows consumer/launcher paths alongside Linux CI.
- Refresh application guides and portable skill guidance with examples of the
  supported features and their ownership contracts.

## 1.3.2 - 10-16-2026

- Include a portable `SKILL.md` for application development with BX Effect.
- Add runnable standalone WireBox and ColdBox recipes with explicit ManagedRuntime
  mappings and lazy Layers that reuse container-owned application services.
- Close active Effect work before framework service teardown, including ColdBox
  reinitialization, and retain expected validation errors as HTTP 400 responses.
- Add standalone injection/shutdown coverage and real HTTP handler, reinit, and
  application-end checks through BoxLang MiniServer in PR and release verification.
- Group framework specs under one hierarchy and expose HTTP verification through
  `box run-script test:frameworks`, using native BoxLang and TestBox server support.
- Pin development-only ColdBox for BoxLang 8.3.0+36. The kernel and production
  dependencies remain independent of the frameworks.

## 1.3.1 - 10-14-2026

- Add runnable application-owned ManagedRuntime, native BoxCache loading/TTL,
  and native validation recipes with integration coverage.
- Verify JDBC rollback, nested synchronous Effects, async context visibility,
  explicit savepoints, failure values, and cooperative interruption with real
  in-memory Derby transactions.
- Replace the shared JDBC connection example with named datasource bindings;
  document native transaction ownership and rollback boundaries.
- Pin a development-only Derby driver and exclude installed development modules
  from packaging. No public Effect API or production dependency changes.
- Update the development TestBox dependency to stable 7.2.0+21.
- Raise the minimum supported BoxLang version to 1.18.0 and update both CI matrices.

## 1.3.0 - 10-12-2026

- Add `Effect::scoped(program)` for local resource and child-Fiber lifetimes.
  Interrupt and await children, then release resources in LIFO order before
  following work or outer recovery, retaining all cleanup failures.
- Isolate Layer memoization per local lifetime while sharing builds with its
  children and preserving inherited Context and ManagedRuntime services.
- Add `Schedule.maxDelay(duration, unit)` for capped retry/repeat waits,
  including deterministic fixed-schedule anchors and finite retry composition.
- Cover local interruption, asynchronous cleanup, Layer ownership, and capped
  TestClock retry timing; benchmark deeply nested local scopes for stack safety.

## 1.2.0 - 10-12-2026

- Propagate Stream element demand through transformations, resources, provisioning,
  recovery, grouping, and concatenation. Unrequested array callbacks no longer run;
  see the Stream guide for the side-effect timing compatibility note.
- Execute sequential `forEach` in the iterative interpreter and collect concurrent
  completions through operation-local native BoxFuture notifications.
- Document cooperative timeouts that await work termination and cleanup, and
  preserve fatal native rejection through both collection completion strategies.
- Strengthen sequential cancellation, cleanup, and concurrent coordination
  coverage. Add collection and selective Stream measurements.
- Verify BoxLang 1.16.0 alongside latest/snapshot, verify main updates, and publish
  only explicit matching version tags without forced republishing.

## 1.1.0 - 9-23-2026

- Add `acquireUseRelease`, `fromExit`, `failCause`, `die`, and `catchTags`, plus
  sequential Stream `takeWhile`, `scan`, and `grouped`.
- Retain failed child cleanup through races, fail-fast collections, root shutdown,
  and managed runtime shutdown. Serialize worker interruption with wait
  unregistration.
- Reject null Queue and PubSub messages lazily, align ServiceTag equality and
  hashing with native BoxLang keys, and use a monotonic live Clock for recurrence.
- Improve Cause traversal, discarded concurrent collections, and deep Stream
  concatenation without changing their public results.
- Define the 1.x public compatibility boundary, check TestBox JSON totals in
  CI, and test on BoxLang `latest` and `snapshot`. Verify installed-module
  activation before publication.

## 1.0.0 — 09-08-2026

Initial release of BX Effect for BoxLang 1.16.0+ and Java 21+, bringing lazy
workflow composition, explicit error handling, structured concurrency, and
resource safety to BoxLang applications. Inspired by Effect, with a dedicated
BoxLang API built on native runtime facilities.

### Effects and error handling

- Lazy constructors and reusable composition through `map`, `flatMap`, `tap`,
  `zip`, and `zipWith`, with synchronous, BoxFuture, and Fiber execution boundaries.
- Distinct expected-failure, defect, and interruption channels represented by
  immutable `Cause` trees and `Exit` outcomes; `Result` for expected-error values
  and integration with native `Attempt` for presence and absence.
- Expected-error recovery and transformation, tagged and conditional recovery,
  explicit full-Cause handling, and outcome inspection with `tapError`,
  `tapCause`, and `exit`.

### Resources and services

- Scoped acquisition and release, `ensuring`, and `onExit`, with idempotent LIFO
  finalization on every exit and preservation of cleanup failures.
- Immutable `Context`, named `ServiceTag` identities, and lazy, composable
  `Layer` recipes with scoped services, nested Context restoration, deterministic
  missing-service diagnostics, and runtime-local sharing across child Fibers.
- Explicitly owned `ManagedRuntime` for one application Layer shared across
  repeated runs, including concurrent first-build sharing, retry after failed
  builds, and shutdown that waits for run cleanup before releasing services.

### Concurrency and coordination

- Native BoxFuture integration and BoxLang executor reuse, with non-blocking
  `runFuture` calls, scoped child Fibers, and best-effort interruption.
- Concurrent `all` and `forEach` with configurable limits, fail-fast defaults,
  and failure accumulation in input order; first-completion racing and
  first-success selection.
- One-shot `Deferred`, scoped Semaphore permits, bounded and unbounded Queue
  buffers, and PubSub broadcast with explicit subscription ownership,
  interruptible backpressure, and shutdown semantics.

### Schedules and streams

- Expected-error retries, successful repetition, sleep, and timeouts, with
  recurrence counts, spaced and fixed timing, exponential backoff, jitter,
  and composable Schedule policies.
- Injectable live Clock and synchronized `TestClock`, shipped for downstream
  deterministic testing without a TestBox dependency.
- Reusable, demand-driven `Stream` descriptions with sequential transformations,
  effectful mapping, filtering, concatenation, recovery, and collection, folding,
  or draining consumers. Each consumption owns a fresh cursor and cleans up on
  completion, failure, early termination, or interruption.
- Resource-backed Stream sources and Queue/PubSub bridges with explicit ownership.

### Diagnostics, performance, and verification

- Optional runtime observer and native logging adapter for execution, Fiber,
  retry, cleanup, and unhandled-defect events; observer failures cannot alter
  outcomes or prevent cleanup.
- Iterative, stack-safe interpretation with a JDK `ArrayDeque` continuation
  stack, direct `map` handling, lazy executor resolution, and reusable concurrent
  completion futures. Cause inspection, transformation, and rendering are also
  stack-safe.
- Correctness-checked benchmarks for deep composition, async work, concurrency,
  Layer sharing, managed runtimes, Streams, Context, and Scope, with warmup,
  monotonic timing, and minimum/median reporting.
- Focused TestBox contracts and CI for BoxLang `1.16.0` and `latest`, including
  executor overrides, package inspection, and isolated installed-consumer checks.
- Public API inventory and guides for error handling, resources, services,
  concurrency, Streams, scheduling, observability, native integrations,
  incremental adoption.

### Correctness fixes included in 1.0

- Correct native live delays and zero-duration TestClock futures, and handle
  fixed-schedule overruns without replaying missed intervals.
- Protect successful acquisition handoffs from interruption and release PubSub,
  Semaphore, and Stream resources before following work or outer recovery.
- Memoize Layer output bindings without leaking the first caller's input Context.
- Strengthen Fiber cancellation so it reaches active nested futures and known
  interruptible waits while preserving interruption as a distinct failure channel.
- Add focused regressions for timing, acquisition, cleanup, and Layer isolation,
  plus elapsed-time lower-bound checks for delay benchmarks.

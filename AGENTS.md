# AGENTS.md

BX Effect is an Effect-inspired BoxLang module. [CONTRIBUTING.md](CONTRIBUTING.md) states the supported BoxLang and Java baselines.

## Sources and boundaries

- For public behavior, use [docs/public-api.md](docs/public-api.md) and the focused guides below; implementation and focused specs are the executable contract. [docs/migrating-to-3.0.md](docs/migrating-to-3.0.md) records the 2.x-to-3.0 changes. Use [GLOSSARY.md](GLOSSARY.md) for shared terminology. User docs describe BX Effect on its own terms: mention Effect only as the inspiration, without mapping names to it.
- [SKILL.md](SKILL.md) ships in the package as portable guidance for applications using BX Effect, so it carries no repository-development content; this file governs development of the module itself.
- Public code imports `models.effect.Effect@bxeffect`; module classes import peers through `bxModules.bxEffect.models.effect...`.
- Keep the kernel independent of application lifecycle, WireBox, interceptors, and annotation scanning. Framework integration is explicit application code under `examples/`: static semantic APIs such as Effect and Layer stay imported values, not WireBox services, and adapters map a runtime or application Layer explicitly.
- Reuse native BoxFuture, AsyncService, named executors, Attempt, caching, logging, JDBC, validation, and scheduling. Before adding a low-level facility, check official BoxLang documentation/source for an existing primitive.

## Read for the subsystem being changed

Paths in the implementation column are relative to `models/effect/`.

| Change | Implementation | Contract and focused specs |
| --- | --- | --- |
| Constructors, operators, outcomes | `Effect.bx`, `EffectRuntime.bx`, `Cause.bx`, `Exit.bx`, `Result.bx`, `internal/CauseRecovery.bx`, `internal/ErrorTagResolver.bx` | [error-model](docs/error-model.md); `tests/specs/core/` |
| Acquisition, finalizers, local lifetimes | `Scope.bx`, `internal/ScopeState.bx`, runtime | [resources](docs/resources.md); `tests/specs/resources/`, especially `AcquisitionSpec.bx` |
| Service provisioning, Layer sharing | `context/`, `internal/LayerRecipe.bx`, `internal/LayerMemo.bx` | [services-and-layers](docs/services-and-layers.md); `tests/specs/context/` |
| Application-lived services | `ManagedRuntime.bx` | [managed-runtime](docs/managed-runtime.md); `tests/specs/runtime/` |
| Futures, Fibers, coordination, shared state | `Fiber.bx`, `FiberSet.bx`, `Deferred.bx`, `Semaphore.bx`, `Queue.bx`, `PubSub.bx`, `Ref.bx`, `SynchronizedRef.bx`, `internal/FiberControl.bx`, `internal/RunMemo.bx` (`cached()`) | [concurrency](docs/concurrency.md); `tests/specs/async/`, `tests/specs/stress/` |
| Retry, repeat, timeout, deterministic time | `Schedule.bx`, `Clock.bx`, `testing/TestClock.bx` | [schedules](docs/schedules.md); `tests/specs/schedule/` |
| Stream sources, operators, consumers | `Stream.bx`, `internal/StreamCursor.bx`, `internal/ConcurrentMapCursor.bx`, `internal/MergeCursor.bx`, `internal/StreamPump.bx`, `internal/GroupedWithinCursor.bx` | [streams](docs/streams.md); `tests/specs/stream/` |
| Runtime diagnostics | runtime, `observability/` | [observability](docs/observability.md); `tests/specs/observability/` |
| Native and framework integration | `examples/` at repository root | [native-integrations](docs/native-integrations.md); `tests/specs/native/`, `tests/specs/frameworks/` |
| Guide, README, and `SKILL.md` snippets | fenced `boxlang`, `bx`, `bxs` and `cfscript` blocks | `tests/specs/docs/DocSnippetSpec.bx` parses each block and rejects `->` lambdas and space indentation |

## Invariants to preserve

- Effects and transformations are lazy; execution starts at a runtime boundary. Keep the instruction graph and interpreter iterative and stack-safe.
- Preserve `Fail`, `Die`, and `Interrupt`, including composite Causes and the cleanup mark on retained failures. Typed recovery (`catchAll` and its peers) handles the first primary `Fail` of a Cause that holds no `Die` and no retained cleanup failure; any other Cause propagates unchanged, and no recovery operator discards a retained cleanup failure. `catchCause` explicitly handles complete Causes. Use Attempt for absence, Result for expected outcomes, and Exit for complete runtime outcomes.
- Effects, Causes, Exits, Results, Contexts, Layers, and Schedules are immutable values. Restore Context after nested provisioning on every exit. Missing services remain wiring defects with deterministic tag diagnostics.
- Scope stops child admission, interrupts and awaits admitted children, then runs idempotent LIFO cleanup. Forked children, including `forkIn` into an enclosing Scope and `FiberSet` members, are admitted atomically under that Scope's lock and follow its interruption and await ordering; a Scope no longer admitting children yields an already-interrupted Fiber, and interrupting the forking Fiber never leaves an unowned child. Acquisition waits stay interruptible; successful acquisition registers release before observing pending interruption, and rejected registration releases immediately. Retain and mark cleanup failures, and continue remaining finalizers.
- A Context or existing service changes visible bindings only. `program.provide(layer)` owns the build in one Scope and runs the body in a separate Scope inside it. Close the body Scope first (stop and await ordinary children, release local resources), then stop workers the services started and release the services once in reverse order before restoring Context on every exit. Keep raw builders, lifecycle mutation and memos internal.
- Layer recipes build in declaration order. Each provide forks the memo, nested provision reuses enclosing builds and siblings build separately. Child Fibers under one owner share in-flight builds. Failed builds reach current waiters and can retry. `local: true` and `Layer::fresh` rebuild.
- Across lifetimes, `forkIn`, FiberSet members and shared `cached()` executions resolve bindings and builds at their target. Test after the temporary service closes, including a fork through another Fiber. Expect the outer value or a missing-service defect. Avoid capturing short-lived handles in closures.
- ManagedRuntime lazily shares one application Layer and gives each run an isolated Scope and its own fork of the private application memo. Submit application workers with `ManagedRuntime.runFork` using only application bindings. Closing rejects submissions with `ManagedRuntimeClosed`, interrupts and awaits active finalization, then releases managed services once.
- Fiber `join()`, `await()` and `interrupt()` are lazy Effects. Use their `Sync` forms at blocking boundaries and `requestInterrupt()` for immediate signalling. Joining propagates the child's Cause. Interruption waits through termination. Claim cleanup failures once.
- Async execution uses native BoxFuture on the configured executor (the module's `defaultExecutor` setting, by default BoxLang's `io-tasks` virtual-thread executor); `runFuture` stays non-blocking to its caller. Replacing internal waits requires a documented native API and benchmark evidence. Cancellation requests reach both the outer task and the active nested future, and native cancellation wrappers remain interruption.
- Worker-thread interruption is registered only around known interruptible Semaphore, Queue, and PubSub instructions and cleared in `finally`. Deferred awaiters use dependent futures so one cancellation cannot cancel the shared result.
- `Ref` updates are compare-and-set loops, so update functions stay pure. `SynchronizedRef` serialises effectful writes through one Semaphore permit, runs each inner Effect exactly once, and commits the write in the permit release. `cached()` memoises per run, never across runs: concurrent first callers share one execution owned by the Scope current when `cached()` ran (by the run's root Scope in another run or once that Scope stops admitting), so interrupting one caller never cancels it for the others; an execution its owning Scope interrupts is not memoised.
- Collections preserve array or named struct shape and default to sequential fail-fast. Accumulation awaits all work and retains Causes in input order. Result mode converts only pure expected failures. Races await loser cleanup. Queue/PubSub ownership and shutdown stay explicit; bounded waits remain interruptible. PubSub subscription lifetime is separate from hub lifetime.
- Each Stream consumer gets a fresh demand-driven cursor and closes it before following work or recovery. Steps that wrap or store an opened cursor use `Effect::handoffInstruction`, so a pending interruption is observed only once the cursor has an owner. A Stream Layer spans one consumption from open through source cleanup. Empty Attempt is completion. Queue sources own no Queue; PubSub sources own only their subscription. Sequential paths retain exact demand; explicit concurrent mapping and merge bound running and completed-undelivered items and await their producer/mapper/pull lifetimes before source release.
- Timeouts and interruption are cooperative. Retry budgets reject new starts at or beyond the deadline, checking before waiting and again after waking. `spaced` waits after completion; `fixed` targets start times and skips missed intervals. Published `testing/TestClock.bx` stays independent of TestBox; repository fixtures belong under `tests/`.
- Correlate diagnostic events by run and log metadata by default. Observers are diagnostic-only: failures cannot change outcomes or prevent cleanup. Terminal events report completed/interrupted Fibers; unhandled-defect events describe only defects reaching a runtime boundary.

## BoxLang conventions

- `tests/specs/conventions/SourceConventionsSpec.bx` enforces the mechanical rules for `.bx`/`.bxs`/`.bxm` files (tabs and LF, file naming and more; see [CONTRIBUTING](CONTRIBUTING.md#source-conventions)). Each failure names the file and line.
- Imported identifiers are reserved case-insensitively. Prefer `program`, `outcome`, and `failureCause` over locals matching imported classes.
- Custom exception types follow `bxeffect[.<namespace>].<DescriptiveName>Exception`; namespaces describe public areas, not implementation directories. Repository-only types use `testing` or `benchmarks`. Expected error tags retain their names; see [error-model](docs/error-model.md).
- Keep named `Effect::try( try: ..., catch: ... )` covered on the minimum runtime. Functions returning an Exit declare `any` because `Exit` type annotations have hit parser issues; if one does, remove only that annotation.
- Function comments describe behavior and arguments; declared return types make `@return` unnecessary.
- Module classes on execution paths reach other module classes through references held in their `static` block, because each imported name costs a class lookup. Follow [class lookups](benchmarks/README.md#class-lookups); the conventions spec rejects the unsafe forms.

## Code review

Reviews apply [CODING_STANDARDS.md](CODING_STANDARDS.md).

## Verification

Commands, runtime selection, report paths, and focused runs are in
[CONTRIBUTING.md](CONTRIBUTING.md#prepare-and-test); run them from the repository
root. Agent-specific rules:

- Run `box install` and `box run-script test:prepare` once in every checkout, including each worktree: the test configs load the module only from the `.boxlang/modules/bxeffect` link it creates.
- Inspect TestBox discovery, expected skips and totals. Require positive passes, zero failures and zero errors.
- Run `box run-script coverage` separately for [ordinary and profiled parity](CONTRIBUTING.md#coverage). Check complete source discovery, compilation, interpreter hits and HTML, LCOV, Cobertura and missed-line reports. Keep instrumentation off for benchmarks. There is no percentage threshold.
- Run the focused package from the table above while iterating, and the full suite before handoff when feasible.
- After `ModuleConfig.bx` or runtime-setting changes, also run the executor override.
- For ColdBox HTTP changes, run `box run-script test:frameworks`; the normal CLI suite skips these HTTP-only cases. The runner starts and stops its own server (`BX_EFFECT_FRAMEWORK_PORT` overrides port 8951); stop only processes you started.
- For metadata/packaging changes, run `box package show`. Change the version in `box.json`, `ModuleConfig.bx` and a `## <version>` heading in `CHANGELOG.md` together; the release workflow rejects a mismatch. Runtime support changes also touch `boxlang.minimumVersion` in `box.json`, README, CONTRIBUTING, SKILL.md, the CI matrix in `.github/workflows/verify.yml`, and the Windows runtime in `.github/workflows/windows.yml`.
- For interpreter/composition changes, run the relevant [benchmarks](benchmarks/README.md). Recorded elapsed time uses imported `java.lang.System.nanoTime()` converted to milliseconds; `getTickCount()` has produced anomalous CLI readings.
- Behavior changes require focused coverage for applicable laziness, failure channels, Context isolation, cancellation, and cleanup contracts. Public API changes also update the inventory, guides, and examples.
- CI behavior is described only in [CONTRIBUTING.md](CONTRIBUTING.md#framework-and-consumer-checks); update it there when workflows change. `tests/ci/release-workflow-test.sh` asserts the release workflow structure.

## Agent skills

### Issue tracker

Issues and specs live in GitHub Issues for tonyjunkes/bx-effect, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Uses the five default triage labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Read the relevant [domain guidance](docs/agents/domain.md) and decisions in [docs/adr/](docs/adr/) before changing a contract. They cover native-first selection (0001), bounded Stream admission (0002), 2.0 alignment (0003), the single-module boundary (0004), service lifetimes (0005) and composable Fiber operations (0006).

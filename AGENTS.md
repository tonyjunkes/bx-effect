# AGENTS.md

BX Effect is an Effect-inspired BoxLang module. [CONTRIBUTING.md](CONTRIBUTING.md) states the supported BoxLang and Java baselines.
Explicit user instructions take precedence; nested AGENTS.md files govern their subtree.

## Sources and boundaries

- For public behavior, use [docs/public-api.md](docs/public-api.md) and the focused guides below. Implementation and focused specs are the executable contract. [docs/coming-from-effect.md](docs/coming-from-effect.md) and [docs/migrating-to-2.0.md](docs/migrating-to-2.0.md) state the Effect 4 alignment and the 1.x-to-2.0 breaking changes; update them when a shared name, the typed-recovery rule, `all`'s default, or Layer sharing changes.
- [README.md](README.md) covers consumers; [CONTRIBUTING.md](CONTRIBUTING.md), [box.json](box.json), and [.github/workflows](.github/workflows) define setup, package scripts, runtime support, and CI. Verify commands against them.
- [SKILL.md](SKILL.md) is portable guidance for applications using BX Effect; this file governs development of the module itself.
- The module must be installed, registered, and activated. Public code imports `models.effect.Effect@bxeffect`; library peers resolve through `bxModules.bxEffect...`.
- Keep the kernel independent of application lifecycle, WireBox, interceptors, and annotation scanning. Framework integration is explicit application code under `examples/`.
- Reuse native BoxFuture, AsyncService, named executors, Attempt, caching, logging, JDBC, validation, and scheduling. Before adding a low-level facility, check official BoxLang documentation/source for an existing primitive.

## Read for the subsystem being changed

Paths in the implementation column are relative to `models/effect/`.

| Change | Implementation | Contract and focused specs |
| --- | --- | --- |
| Constructors, operators, outcomes | `Effect.bx`, `EffectRuntime.bx`, `Cause.bx`, `Exit.bx`, `Result.bx` | [error-model](docs/error-model.md); `tests/specs/core/` |
| Acquisition, finalizers, local lifetimes | `Scope.bx`, runtime | [resources](docs/resources.md); `tests/specs/resources/`, especially `AcquisitionSpec.bx` |
| Service provisioning, Layer sharing | `context/`, `internal/LayerMemo.bx` | [services-and-layers](docs/services-and-layers.md); `tests/specs/context/` |
| Application-lived services | `ManagedRuntime.bx` | [managed-runtime](docs/managed-runtime.md); `tests/specs/runtime/` |
| Futures, Fibers, coordination | `Fiber.bx`, `FiberSet.bx`, `Deferred.bx`, `Semaphore.bx`, `Queue.bx`, `PubSub.bx`, `internal/FiberControl.bx` | [concurrency](docs/concurrency.md); `tests/specs/async/`, `tests/specs/stress/` |
| Retry, repeat, timeout, deterministic time | `Schedule.bx`, `Clock.bx`, `testing/TestClock.bx` | [schedules](docs/schedules.md); `tests/specs/schedule/` |
| Stream sources, operators, consumers | `Stream.bx`, `internal/StreamCursor.bx`, `internal/ConcurrentMapCursor.bx`, `internal/MergeCursor.bx` | [streams](docs/streams.md); `tests/specs/stream/` |
| Runtime diagnostics | runtime, `observability/` | [observability](docs/observability.md); `tests/specs/observability/` |
| Native and framework integration | `examples/` at repository root | [native-integrations](docs/native-integrations.md); `tests/specs/native/`, `tests/specs/frameworks/` |
| Guide, README, and `SKILL.md` snippets | fenced `boxlang`, `bx`, `bxs` and `cfscript` blocks | `tests/specs/docs/DocSnippetSpec.bx` parses each block and rejects `->` lambdas and space indentation |

## Invariants to preserve

- Effects and transformations are lazy; execution starts at a runtime boundary. Keep the instruction graph and interpreter iterative and stack-safe.
- Preserve `Fail`, `Die`, and `Interrupt`, including composite Causes and the cleanup origin of retained failures. Typed recovery (`catchAll` and its peers) handles the first primary `Fail` of a Cause that holds no `Die` and no retained cleanup failure; any other Cause propagates unchanged. `catchCause` explicitly handles complete Causes. Use Attempt for absence, Result for expected outcomes, and Exit for complete runtime outcomes.
- Effects, Causes, Exits, Results, Contexts, Layers, and Schedules are immutable values. Restore Context after nested provisioning on every exit. Missing services remain wiring defects with deterministic tag diagnostics.
- Scope stops child admission, interrupts and awaits admitted children, then runs idempotent LIFO cleanup. Forked children, including `forkIn` into an enclosing Scope and `FiberSet` members, are children of that Scope for admission, interruption and await ordering and are admitted atomically under that Scope's lock; a Scope no longer admitting children yields an already-interrupted Fiber, and interrupting the forking Fiber never leaves an unowned child. Acquisition waits stay interruptible; successful acquisition registers release before observing pending interruption. Rejected registration releases immediately. Retain cleanup failures and continue remaining finalizers. Retained cleanup failures are marked as cleanup, and no recovery operator discards them.
- Layer recipes build in declaration order. Memoization is private to the owning provide, local Scope or runtime: each provide forks the memo, nested provision reuses enclosing builds, and siblings build separately. A provide releases its own builds when the provided Effect exits, on every exit, in reverse order, before restoring Context. Child Fibers under one owner share its in-flight builds; failed builds reach current waiters and can retry. `local: true` and `Layer::fresh` rebuild. Builder closures are not a declared dependency graph.
- ManagedRuntime lazily shares one application Layer and gives each run an isolated Scope; each run forks the private application memo. `forkDetach` Fibers, including those forked from finalizers, register in the same active-run registry as `runFork` with their own Scope and memo fork; detaching while closing yields an already-interrupted Fiber. Closing rejects new runs, interrupts and awaits active finalization, then releases managed services once. Keep its Context and memo private.
- Async execution uses native BoxFuture on BoxLang's `io-tasks` virtual-thread executor; `runFuture` stays non-blocking to its caller. Replacing internal waits requires a documented native API and benchmark evidence. Cancellation requests reach both the outer task and active nested future, and native cancellation wrappers remain interruption.
- Worker-thread interruption is registered only around known interruptible Semaphore, Queue, and PubSub instructions and cleared in `finally`. Deferred awaiters use dependent futures so one cancellation cannot cancel the shared result.
- Collections default to fail-fast; explicit accumulation awaits all work and retains Causes in input order. Queue/PubSub ownership and shutdown stay explicit; bounded waits remain interruptible. PubSub subscription lifetime is separate from hub lifetime.
- Each Stream consumer gets a fresh demand-driven cursor, closes it before following work or recovery, and retains an idempotent release fallback during opening. Empty Attempt is completion. Queue sources own no Queue; PubSub sources own only their subscription. Sequential paths retain exact demand; explicit concurrent mapping and merge bound running and completed-undelivered items and await their producer/mapper/pull lifetimes before source release.
- Timeouts and interruption are cooperative. `spaced` waits after completion; `fixed` targets start times and skips missed intervals. Published `testing/TestClock.bx` stays independent of TestBox; repository fixtures belong under `tests/`.
- Observers are diagnostic-only: failures cannot change outcomes or prevent cleanup. Terminal events report completed/interrupted Fibers; unhandled-defect events describe only defects reaching a runtime boundary.

## BoxLang conventions

- Use tabs and LF in `.bx`/`.bxs`/`.bxm` files. Name script and template files in lower camelCase (`index.bxs`); classes stay PascalCase. A template that is entirely script is a `.bxs` file without `<bx:script>` tags. Expand `finally` blocks, including single-statement cleanup.
- Imported identifiers are reserved case-insensitively. Prefer `program`, `outcome`, and `failureCause` over locals matching imported classes.
- Custom exception types follow `bxeffect[.<namespace>].<DescriptiveName>Exception`; namespaces describe public areas, not implementation directories. Repository-only types use `testing` or `benchmarks`. Example application code under `examples/` uses its own non-`bxeffect` namespace. Expected error tags retain their names; see [error-model](docs/error-model.md).
- Static semantic APIs such as Effect and Layer are imported values, not WireBox services. Optional adapters explicitly map a runtime or application Layer.
- Keep named `Effect::try( try: ..., catch: ... )` covered on the minimum runtime. If an `Exit` type annotation hits a parser issue, remove only that annotation.
- Function comments describe behavior and arguments; declared return types make `@return` unnecessary.

## Code Review Rules

- Trace changed behavior through callers and the relevant subsystem guide/spec.
  Check whether tests miss a failing path; passing tests alone do not establish correctness.
- For lifetime or concurrency changes, examine acquisition/cancellation handoffs,
  concurrent close or reinit, and finalization ordering against the invariants above.
  Findings should describe the triggering sequence and observable failure.
- For integration, packaging, or workflow changes, follow the consumer path:
  module activation/imports, minimum-runtime APIs, platform-specific launcher
  branches, and automatic release behavior. Check examples as executable code.

## Verification

Commands, runtime selection, report paths, and focused runs are in
[CONTRIBUTING.md](CONTRIBUTING.md#prepare-and-test). Run them from the repository
root after `box install`. Agent-specific rules:

- Inspect TestBox totals: require positive passes, zero failures, and zero errors; process exit status alone is insufficient.
- Run the focused package from the table above while iterating, and the full suite before handoff when feasible.
- For module/runtime settings, also run the executor override from CONTRIBUTING.
- Native compiler `main` exits the JVM; the preparation runner uses its public per-file API.
- For ColdBox HTTP changes, run `box run-script test:frameworks`; the normal CLI suite skips these HTTP-only cases. See [CONTRIBUTING.md](CONTRIBUTING.md#framework-and-consumer-checks).
- For metadata/packaging changes, run `box package show`. Keep version changes aligned in `box.json`, `ModuleConfig.bx`, `CHANGELOG.md`, and the release workflow; runtime support changes also touch README, CONTRIBUTING, test configs, the CI matrix in `.github/workflows/verify.yml`, and the Windows runtime in `.github/workflows/windows.yml`.
- For interpreter/composition changes, run the relevant [benchmarks](benchmarks/README.md). Recorded elapsed time uses imported `java.lang.System.nanoTime()` converted to milliseconds; `getTickCount()` has produced anomalous CLI readings.
- Behavior changes require focused coverage for applicable laziness, failure channels, Context isolation, cancellation, and cleanup contracts. Public API changes also update the inventory, guides, and examples.
- CI behavior is described only in [CONTRIBUTING.md](CONTRIBUTING.md#framework-and-consumer-checks); update it there when workflows change. `tests/ci/release-workflow-test.sh` asserts the release workflow structure.

## Agent skills

### Issue tracker

Issues and specs live in GitHub Issues for tonyjunkes/bx-effect, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Uses the five default triage labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one root `GLOSSARY.md` plus `docs/adr/`, both created only when needed. See `docs/agents/domain.md`.

# Coming from Effect

BX Effect is an Effect-inspired BoxLang module, and since 2.0 the names it shares
with Effect 4 mean the same thing, so code and habits carry over. This guide lists
the names that match, the places where BX Effect deliberately differs, what
BoxLang already provides without the kernel, and where each added feature is
documented. [ADR 0003](adr/0003-effect-alignment-and-complementary-features.md)
records the rule behind these choices. It extends
[ADR 0001](adr/0001-native-first-feature-selection.md): a feature is accepted only
for a concrete BoxLang workflow, built on the native facility where one exists.

Upgrading from BX Effect 1.x? Use the [migration guide](migrating-to-2.0.md).

## Aligned names

These names behave as in Effect 4. The 1.x behaviour of each changed name stays
available under its Effect 4 name.

| BX Effect | Behaviour | Details |
| --- | --- | --- |
| `Effect::race( effects )`, `Effect::raceAll( effects )` | The first **success** wins. The other contenders are interrupted and awaited, finalizers included. If every contender fails, the Cause is a parallel Cause of every failure in input order. The array shape generalises Effect's two-argument `race`. | [Racing and fallbacks](concurrency.md#racing-and-fallbacks) |
| `Effect::raceFirst( effects )` | The first **completion**, success or failure, wins. This is the 1.x `race`. | [Racing and fallbacks](concurrency.md#racing-and-fallbacks) |
| `Effect::firstSuccessOf( effects )` | Prioritised fallbacks. Alternatives run one after another, later ones never run after a success, and when all fail the Cause is the last alternative's. | [Racing and fallbacks](concurrency.md#racing-and-fallbacks) |
| `Effect::all( effects )` | Sequential by default (`concurrency: 1`), with no child Fibers. `concurrency: "unbounded"` or a number opts into parallel work. | [Concurrency](concurrency.md#async-execution-model) |
| `catchAll`, `catchIf`, `catchTag`, `catchTags`, `orElse`, `tapError`, `retry` | Handle the first expected failure of a Cause that holds no defect. Accumulated failures and a failure next to an interruption are recoverable. `catchCause` handles complete Causes. | [Typed recovery](error-model.md#typed-recovery) |
| `mapError` | Maps every expected failure in place. | [Typed recovery](error-model.md#typed-recovery) |
| `provide` | Each `provide` forks the Layer memo: nested provides reuse enclosing builds, siblings build separately, and a provide releases its builds when its program exits. `local: true` and `Layer::fresh` rebuild. | [Layer sharing](services-and-layers.md#layer-sharing) |
| `fork`, `forkIn`, `forkDetach`, `Effect::scope()` | Fibers are owned by a Scope. `forkIn( scope )` chooses the owner, and `forkDetach` leaves the Scope. | [Forking into an outer Scope](resources.md#forking-into-an-outer-scope) |
| `result()`, `ignore()`, `retryOrElse`, `catchDefect`, `timeoutOption`, `onInterrupt`, `Effect::serviceOption` | The small operators of the same names. | [Recovery operators](error-model.md#recovery-operators), [Schedules](schedules.md) |
| `TestClock` | Deterministic time for schedules and timeouts. | [Schedules](schedules.md) |
| `timeout` | Fails with `{ _tag: "TimeoutError", duration, unit }`. | [Schedules](schedules.md) |

## Intentional differences

BX Effect keeps these differences from Effect 4 on purpose, each for a
BoxLang-specific reason. They are the rules that [ADR 0003](adr/0003-effect-alignment-and-complementary-features.md)
records, and they apply even where an Effect name is shared.

### Cleanup failures are retained and never discarded

A failed finalizer, release, race loser, child shutdown, Stream cursor close or
concurrent mapper is retained after the primary outcome and marked as cleanup.
Typed recovery skips any Cause that contains a retained cleanup failure and lets
it propagate unchanged, as it does for a Cause with a defect. Effect 4 handles
the first failure and drops the rest. Here a failed release is never swallowed by
`catchAll`, so a leaked connection reaches your error handler:

```boxlang
import models.effect.Effect@bxeffect;

body = Effect::scoped(
	Effect::acquireRelease( openConnection(), connection => closeConnection( connection ) )
		.flatMap( connection => runQuery( connection ) )
);

// If closeConnection fails, catchAll is skipped and the Cause propagates.
guarded = body.catchAll( failure => Effect::succeed( fallbackRows ) );

// To handle it deliberately, use catchCause and inspect the leaves.
tolerant = body.catchCause( failureCause => Effect::sync( () => {
	for ( reason in failureCause.reasons() ) {
		if ( reason.isCleanup() ) {
			writeLog( text: "cleanup failed: " & jsonSerialize( reason.error() ), type: "warning", log: "application" );
		}
	}
	return fallbackRows;
} ) );
```

Accumulated failures from `all( effects, { mode: "accumulate" } )` are all
primary, so the cleanup rule never disables accumulate-to-400 handling.

### The Cause stays a tree

`Cause` keeps its `Fail`, `Die` and `Interrupt` leaves joined by `sequential` and
`parallel` nodes. `cause.reasons()` returns the flat list of leaves in order as
a view of that tree, and `isCleanup()` on a leaf tells a cleanup failure from a
primary one. The tree constructors and accessors are unchanged, so ordering
information is never lost. See [Inspecting a Cause](error-model.md#inspecting-a-cause).

### Mixed Causes keep their typed failures

When a Cause holds a defect next to expected failures, Effect 4 converts the typed
errors to defects. BX Effect does not: `Fail`, `Die` and `Interrupt` stay intact,
the typed handlers are skipped, and the complete Cause propagates for
`catchCause`, `Exit` or `catchDefect` to inspect.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Cause@bxeffect;

mixed = Effect::failCause( Cause::parallel( Cause::fail( "e" ), Cause::die( "bug" ) ) );

// catchAll is skipped; failures() still reports "e" and defects() reports "bug".
outcome = Effect::runSyncExit( mixed.catchAll( failure => Effect::succeed( "handled" ) ) );
println( jsonSerialize( outcome.cause().failures() ) ); // ["e"]
```

### `Attempt` stands in for `Option`

Absence is native to BoxLang, so BX Effect has no `Option` type. Use the native
`Attempt` for presence and absence: `Effect::fromAttempt( value, onEmpty )`
lifts one into an Effect, `timeoutOption` and `Effect::serviceOption` succeed
with one, an empty `Attempt` ends a Stream, and `Result` carries success or an
expected failure. Unlike `Option`, an `Attempt` cannot hold `null`: a `null`
success of `timeoutOption` reads as a timeout, and a service bound to `null`
reads as absent. Use `timeout().catchTag( "TimeoutError", ... )` when a `null`
success matters.

### `catchAll` keeps its name

Effect 4 spells the handler `catch`, which is a BoxLang keyword. BX Effect keeps
`catchAll` and its peers `catchIf`, `catchTag`, `catchTags` and `catchCause`.

### No `Effect.gen`: compose by chaining

BoxLang has no generator-based `Effect.gen`. Programs compose with `map`,
`flatMap`, `tap`, `zip` and the collection operators:

```boxlang
import models.effect.Effect@bxeffect;

checkout = loadCart( cartId )
	.flatMap( cart => chargeCard( cart ).as( cart ) )
	.tap( cart => sendReceipt( cart ) )
	.map( cart => { status: 200, orderId: cart.id } );
```

### `fork` has no `forkChild` alias

`fork` keeps its name and its ownership by the current Scope, so it needs no
alias. `forkIn` and `forkDetach` cover the other ownership choices, and `forkScoped`
is not provided because `fork` already behaves that way.

### Not in 2.0

Effect 4 features without a concrete BoxLang workflow are not provided:
`Schedule.fibonacci` (use `Schedule::exponential` with `maxDelay` and
`jittered`) and a `forkChild` alias. Other Effect 4 items are not in 2.0 either:

- Operators that are candidates for a 2.x release: `orElseSucceed`, `tapDefect`,
  `when`, `timed`, `timeoutOrElse`, `modifyDelay` and `windowed`.
- Effect-specific forms: `Effect.gen`/`Effect.fn`, `Equal`/`Hash`/`Data`/`Duration`,
  `Supervisor`, `ExecutionPlan`, `PartitionedSemaphore` and `RateLimiter`.
- Larger items: Queue and PubSub sliding, dropping and replay strategies, Latch,
  request batching, `RcRef`/`RcMap`/`ScopedRef`/`LayerMap`, `SubscriptionRef` and
  `FiberMap`/`FiberHandle`.

## BoxLang-native replacements

BoxLang already covers these Effect 4 modules, so they stay out of the kernel.
Use the native facility inside an Effect, usually behind a Layer:

| Effect 4 | Use in BoxLang |
| --- | --- |
| Schema | `isValid`. See [Input validation](native-integrations.md#input-validation). |
| Cache | BoxCache. See [BoxCache](native-integrations.md#boxcache). |
| Pool | JDBC datasource pooling. See [JDBC and transactions](native-integrations.md#jdbc-and-transactions). |
| Config | `getSystemSetting` and module settings. |
| cron | The BoxLang Scheduler owns recurring jobs. See [Scheduled tasks](native-integrations.md#scheduled-tasks). |
| STM | The `lock` component and `Semaphore`. `SynchronizedRef` covers effectful updates of one value. |
| Metric, Tracer | The observer adapters. See [Runtime observability](observability.md). |
| Platform modules (HTTP, SQL, RPC, AI, Cluster, Workflow, CLI) | Native BoxLang HTTP, JDBC, files and tooling. See [integration recipes](native-integrations.md). |

Configuration is a Layer that reads a native setting once:

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

Settings = ServiceTag::of( "app/Settings" );

SettingsLive = Layer::effect(
	Settings,
	Effect::sync( () => {
		return { baseUrl: getSystemSetting( "API_BASE_URL", "https://api.example.test" ) };
	} )
);
```

Three additions sit on top of a native facility. They complement it rather than
replace it:

| Addition | Native facility | What BX Effect adds |
| --- | --- | --- |
| `cached()` | BoxCache `getOrSet` is a key-based, TTL, cross-request cache. | An in-run Effect memo: the source runs once per run and later callers replay its outcome. No TTL, no key, no cross-run storage. See [cached](concurrency.md#cached). |
| `Schedule::cron( expression, timezone )` | The BoxLang Scheduler owns recurring jobs and calendar scheduling. | Only the delay to the next fire time, computed by the native `CronExpression` against the runtime Clock, for a retry or repeat inside one run. It registers no task. See [Cron-aligned waits](schedules.md#cron-aligned-waits). |
| `Ref` and `SynchronizedRef` | JDK atomics through interop and the `lock` component. | Lazy, interruptible Effects over `AtomicReference`, with effectful updates serialised by a one-permit Semaphore. See [Ref and SynchronizedRef](concurrency.md#ref-and-synchronizedref). |

Other native pointers: `asyncAny` returns the first completed future but does not
interrupt or await the losers (use `raceFirst`), and BoxLang's `each` is
sequential unless `parallel` is set, which matches `all`'s default.

## Features added in 2.0

Each addition below has a BoxLang workflow and builds on a native facility.

| Feature | Use it for | Guide |
| --- | --- | --- |
| `Cause.reasons()`, `isCleanup()`, `hasCleanup()` | Logging the ordered leaves of a failure with cleanup failures apart from the primary one. | [Inspecting a Cause](error-model.md#inspecting-a-cause) |
| `result()`, `ignore()`, `retryOrElse`, `catchDefect` | Turning expected failures into values, best-effort side effects, falling back after retries, and containing defects at a request boundary. | [Recovery operators](error-model.md#recovery-operators) |
| `timeoutOption`, `onInterrupt`, `Effect::serviceOption` | Optional enrichment calls, reacting to cancellation, and optional services. | [Schedules](schedules.md), [Services and Layers](services-and-layers.md) |
| `Schedule::during`, `upTo`, `addDelay` | A total retry budget and honouring `Retry-After`. | [Total-time budgets](schedules.md#total-time-budgets), [Adding to delays](schedules.md#adding-to-delays) |
| `Schedule::cron` | Waiting for a calendar boundary inside one run. | [Cron-aligned waits](schedules.md#cron-aligned-waits) |
| `Ref`, `SynchronizedRef` | Shared state updated across concurrent Fibers. | [Ref and SynchronizedRef](concurrency.md#ref-and-synchronizedref) |
| `Effect::scope()`, `forkIn` | A worker that outlives an inner scoped region but not the outer run. | [Forking into an outer Scope](resources.md#forking-into-an-outer-scope) |
| `forkDetach` | Application-lived background work owned by a ManagedRuntime. | [Application-lived background work](managed-runtime.md#application-lived-background-work) |
| `FiberSet` | Workers started over time, owned by one Scope. | [FiberSet](concurrency.md#fiberset) |
| `Stream.merge`, `Stream::mergeAll` | Fanning in pull-based sources. | [Merging pull-based sources](streams.md#merging-pull-based-sources) |
| `cached()` | One expensive lookup shared within a request. | [cached](concurrency.md#cached) |
| Metrics observer example | Exporting Fiber counters to your metrics system. | [Metrics counters](observability.md#metrics-counters) |

The complete method list is in the [public API inventory](public-api.md).

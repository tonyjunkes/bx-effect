# Migrating from 1.x to 2.0

> This historical guide uses the 1.x and 2.0 APIs. For current Fiber calls,
> races and service ownership, continue with [Migrating to 3.0](migrating-to-3.0.md).

BX Effect 2.0 is a major release. Typed recovery, `race`, `firstSuccessOf`,
`all`'s default and Layer sharing change behaviour. Three 1.x behaviours stay
available under another name: the 1.x `race` is `raceFirst`, the 1.x
`firstSuccessOf` is `race`, and the 1.x `all` is
`all( ..., { concurrency: "unbounded" } )`. There are no compatibility
switches: a name has one meaning in 2.0. Every other 1.x API keeps its name and
behaviour, so code that uses only `sync`, `try`, `flatMap`, `forEach`, Streams,
Scopes, `ManagedRuntime` and the other APIs not listed below needs no change.

Every snippet below is an excerpt: `validateName`,
`loadOrders` and similar helpers stand for your own code.

## Upgrade checklist

Search your application and its tests for these, then follow the section.

| Search for | What changed | Section |
| --- | --- | --- |
| `catchAll`, `catchIf`, `catchTag`, `catchTags`, `orElse`, `Stream.catchAll` | They now handle accumulated Causes and `Fail` plus `Interrupt`, but skip a Cause that is only a retained cleanup failure. | [Typed recovery](#typed-recovery) |
| `tapError`, `retry`, `mapError` | Same rule; `mapError` maps every failure. | [Typed recovery](#typed-recovery) |
| `Effect::race(`, `.race(` | `race` returns the first success. The 1.x behaviour is `raceFirst`. | [Racing](#racing) |
| `firstSuccessOf` | It tries alternatives one after another. The 1.x behaviour is `race` or `raceAll`. | [Racing](#racing) |
| `bxeffect.EmptyRaceException` | `raceFirst` and `raceAll` have their own empty-array types. | [Racing](#racing) |
| `Effect::all(` with no `concurrency` | It runs one item at a time. | [`all` runs sequentially](#all-runs-sequentially) |
| `.provide(` of one Layer in several places | Siblings build separately and release at exit. | [Layer sharing](#layer-sharing) |

After changing code, run your tests. A hung test usually points at `all`; a test
that counts builds or opens a second connection points at Layer sharing.

## Typed recovery

In 1.x, `catchAll` and its peers handled a Cause only when it was exactly one
`Fail`. Failures collected by `mode: "accumulate"`, a failure next to an
interruption, and a failed release after success had other shapes, so most
handlers skipped them, except that single failed release, which `catchAll`
handled and hid.

In 2.0, one rule covers `catchAll`, `catchIf`, `catchTag`, `catchTags`, `orElse`,
`tapError`, `retry`, `retryOrElse`, `result`, `ignore`, sequential
`firstSuccessOf` and `Stream.catchAll`:

- A Cause that holds a defect (`Die`), or a failure retained from cleanup, skips
  the handler and propagates unchanged.
- Otherwise the handler receives the **first** primary `Fail`. The other
  primary failures and interruptions in that Cause are consumed with it.
- A Cause that holds only interruptions is never handled.

`catchCause` still handles every Cause. See the
[typed recovery guide](error-model.md#typed-recovery) for the complete rule.

### Accumulated failures are recoverable

1.x skipped the Cause of `all( ..., { mode: "accumulate" } )`, so a handler
that answered 400 had to inspect the whole Cause.

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: catchAll ignored the accumulated Cause, so recovery used catchCause.
signup = Effect::all(
	[ validateName( name ), validateEmail( email ) ],
	{ mode: "accumulate" }
).catchCause( failureCause => Effect::succeed( { status: 400, body: failureCause.failures() } ) );
```

In 2.0, `catchAll` handles it with the first failure. The other failures are
consumed with it:

```boxlang
import models.effect.Effect@bxeffect;

// 2.0: the handler receives the first expected failure.
signup = Effect::all(
	[ validateName( name ), validateEmail( email ) ],
	{ mode: "accumulate" }
).catchAll( firstFailure => Effect::succeed( { status: 400, body: [ firstFailure ] } ) );
```

To answer with every message, keep `catchCause` but let defects and failed
cleanup through, which the typed operators now do for you:

```boxlang
import models.effect.Effect@bxeffect;

signup = Effect::all(
	[ validateName( name ), validateEmail( email ) ],
	{ mode: "accumulate" }
).catchCause( failureCause => failureCause.isDefect() || failureCause.hasCleanup()
	? Effect::failCause( failureCause )
	: Effect::succeed( { status: 400, body: failureCause.failures() } )
);
```

### A Cause that is only a retained cleanup failure propagates

This is the one change that makes a handler stop running. When a body succeeds
and its release then fails, the Cause is a single `Fail` that came from
cleanup. 1.x `catchAll` handled it as an ordinary failure and discarded the
failed release. 2.0 never discards a failure retained from cleanup, so the
handler is skipped and the Cause propagates unchanged. The same holds for a
failed release after a primary failure, which 1.x already propagated.

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: closeConnection fails after runQuery succeeds; catchAll "recovered" and
// the failed release disappeared.
rows = Effect::scoped(
	Effect::acquireRelease( openConnection(), connection => closeConnection( connection ) )
		.flatMap( connection => runQuery( connection ) )
).catchAll( failure => Effect::succeed( fallbackRows ) );
```

If you want to tolerate a failed release, say so with `catchCause`, and keep
the failure visible. `hasCleanup()` is true for the retained failure and
`isDefect()` lets a real defect through:

```boxlang
import models.effect.Effect@bxeffect;

// 2.0: handle the complete Cause explicitly.
rows = Effect::scoped(
	Effect::acquireRelease( openConnection(), connection => closeConnection( connection ) )
		.flatMap( connection => runQuery( connection ) )
).catchCause( failureCause => failureCause.isDefect()
	? Effect::failCause( failureCause )
	: Effect::sync( () => {
		writeLog( text: "cleanup failed: " & jsonSerialize( failureCause.failures() ), type: "warning", log: "application" );
		return fallbackRows;
	} )
);
```

The same applies to a defect: `catchAll` never handled one, and still does not.
`catchDefect( handler )` is the new typed way to contain one (see
[recovery operators](error-model.md#recovery-operators)).

### Tag operators test only the first failure

`catchTag`, `catchTags` and `catchIf` test the first primary failure of the
Cause. If it does not match, the Cause propagates unchanged even when a later
failure would have matched.

```boxlang
import models.effect.Effect@bxeffect;

checks = Effect::all(
	[ Effect::fail( { _tag: "NotFound" } ), Effect::fail( { _tag: "Forbidden" } ) ],
	{ mode: "accumulate" }
);

// 1.x: neither call matched; the accumulated Cause propagated.
// 2.0: the first failure is NotFound, so only the first call recovers.
handledNotFound = checks.catchTag( "NotFound", failure => Effect::succeed( "missing" ) );
unchanged = checks.catchTag( "Forbidden", failure => Effect::succeed( "denied" ) );
```

### `tapError`, `retry` and `mapError`

`tapError` ran only for a Cause that was exactly one `Fail`. In 2.0 it runs once
with the first failure and re-emits the original Cause, so the accumulated
failures stay intact:

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: the audit callback never ran for an accumulated Cause.
// 2.0: it runs once with the first failure; the Cause is re-emitted unchanged.
audited = signup.tapError( firstFailure => Effect::sync( () => writeLog( text: jsonSerialize( firstFailure ), log: "application" ) ) );
```

`retry` retried only a lone `Fail`. In 2.0 it also retries an accumulated Cause
or a `Fail` next to an `Interrupt`, and when the retries run out the final Cause
is that first `Fail` alone. A defect or a retained cleanup failure is still
never retried:

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Schedule@bxeffect;

// 1.x: an accumulated failure was returned after one attempt.
// 2.0: it is retried twice more, then fails with Fail( first failure ).
loaded = Effect::suspend( () => loadAll() ).retry( Schedule::recurs( 2 ) );
```

`mapError` mapped only a lone `Fail`. In 2.0 it maps **every** failure in place,
including failures retained from cleanup, and keeps defects, interruptions,
cleanup marks and order:

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: an accumulated Cause passed through with its original errors.
// 2.0: every failure is mapped; the Cause keeps its shape.
labelled = Effect::all(
	[ Effect::fail( "a" ), Effect::fail( "b" ) ],
	{ mode: "accumulate" }
).mapError( failure => { _tag: "ValidationFailed", field: failure } );
```

### Interruption of the running Fiber still applies

A handler can now run for a Cause that contains an `Interrupt` next to a `Fail`
(1.x never handled one). Recovery acts on the Cause value and never clears an
interruption request against the running Fiber, so a Fiber that is interrupted
while a handler runs still ends in interruption at the next cooperative check:

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Cause@bxeffect;

failedAndInterrupted = Effect::failCause( Cause::parallel( Cause::fail( "e" ), Cause::interrupt( "other-fiber" ) ) );

// 1.x: the Cause was not a lone Fail, so the handler was skipped.
// 2.0: the handler runs with "e"; interrupting this Fiber still stops it.
fiber = Effect::runFork( failedAndInterrupted.catchAll( failure => Effect::sleep( 10, "seconds" ).as( "recovered" ) ) );
fiber.interrupt();
```

## Racing

`race` and `raceAll` return the first **success**, `raceFirst` returns the first
completion, and `firstSuccessOf` runs one alternative after another. The racing
operators interrupt and await the losing contenders, finalizers included, and
retain a failed loser release after the primary outcome with its cleanup mark.

### `race` returns the first success

In 1.x, `race` returned whichever effect finished first, success or failure. A
contender that failed quickly decided the whole race. In 2.0, a contender that
fails does not win; the race fails only when every contender fails, with a
parallel Cause of every failure in input order.

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: the replica fails first, so the whole race failed with its error.
rows = Effect::race( [
	queryOrders( "primary", customerId ),
	queryOrders( "replica", customerId )
] );
```

```boxlang
import models.effect.Effect@bxeffect;

// 2.0: the first successful read wins; a replica that fails fast does not.
rows = Effect::race( [
	queryOrders( "primary", customerId ),
	queryOrders( "replica", customerId )
] );

// 2.0: the 1.x behaviour, "whichever finishes first", is raceFirst.
firstToFinish = Effect::raceFirst( [
	buildReport( reportId ),
	clientDisconnected.await().flatMap( () => Effect::fail( { _tag: "ClientDisconnected" } ) )
] );
```

Replace every 1.x `race` that relied on the first completion with `raceFirst`.
It is the same operation, including loser interruption and awaiting. `raceAll`
is an alias of `race`.

### `firstSuccessOf` runs sequentially

In 1.x, `firstSuccessOf` started every effect at once and kept the first
success, which is what `race` does in 2.0. In 2.0 it is a prioritised list of
fallbacks: each alternative runs to completion in the current Fiber, later
alternatives never run once one succeeds, and the failure is the **last**
alternative's Cause. A defect, an interruption or a retained cleanup failure
stops the sequence and propagates unchanged, following the typed recovery rule.

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: all three sources were queried at the same time, including the paid one.
product = Effect::firstSuccessOf( [
	loadProductFromDatabase( productId ),
	loadProductFromCache( productId ),
	fetchProductFromVendor( productId )
] );
```

```boxlang
import models.effect.Effect@bxeffect;

// 2.0: the vendor is called only when the database and the cache both failed.
product = Effect::firstSuccessOf( [
	loadProductFromDatabase( productId ),
	loadProductFromCache( productId ),
	fetchProductFromVendor( productId )
] );

// 2.0: to keep the 1.x behaviour of querying every source at once, race them.
fastest = Effect::race( [
	loadProductFromDatabase( productId ),
	loadProductFromCache( productId ),
	fetchProductFromVendor( productId )
] );
```

### Empty arrays have one exception type per constructor

Each constructor rejects an empty array when the program is built. `race` keeps
`bxeffect.EmptyRaceException` and `firstSuccessOf` keeps
`bxeffect.EmptyFirstSuccessException`. `raceAll` throws the new
`bxeffect.EmptyRaceAllException` and `raceFirst` the new
`bxeffect.EmptyRaceFirstException`. Code that caught `EmptyRaceException` around
a 1.x `race` that is now `raceFirst` must catch the new type:

```boxlang
import models.effect.Effect@bxeffect;

// 1.x
try {
	program = Effect::race( contenders );
} catch ( any error ) {
	if ( error.type != "bxeffect.EmptyRaceException" ) {
		rethrow;
	}
	program = Effect::fail( { _tag: "NoContenders" } );
}

// 2.0: after replacing race with raceFirst
try {
	program = Effect::raceFirst( contenders );
} catch ( any error ) {
	if ( error.type != "bxeffect.EmptyRaceFirstException" ) {
		rethrow;
	}
	program = Effect::fail( { _tag: "NoContenders" } );
}
```

## `all` runs sequentially

`Effect::all` now defaults to `concurrency: 1`, as `forEach` always did. It runs
the items in order in the current interpreter with no child Fibers, a failure
skips the items that have not started, and an interruption stops before the
next one. Results and accumulated Causes still follow input order at every
concurrency. A handler that loads or notifies N related items no longer opens N
JDBC connections or HTTP calls by accident.

Pass `concurrency: "unbounded"` for the 1.x behaviour, or a positive integer
to bound it:

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: every notification started at once.
notified = Effect::all( orders.map( order => notifyCustomer( order ) ) );
```

```boxlang
import models.effect.Effect@bxeffect;

// 2.0: one at a time, the default.
notified = Effect::all( orders.map( order => notifyCustomer( order ) ) );

// 2.0: at most four at a time.
bounded = Effect::all( orders.map( order => notifyCustomer( order ) ), { concurrency: 4 } );

// 2.0: the 1.x behaviour, only when the provider can take it.
everything = Effect::all( orders.map( order => notifyCustomer( order ) ), { concurrency: "unbounded" } );
```

Watch for branches that **wait on each other**. A branch that awaits a Deferred
completed by a later branch was released in 1.x because both branches ran
together. Sequentially, the waiting branch blocks the run before the later
branch starts, so the program hangs (a `timeout` turns that into a
`TimeoutError`):

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Deferred@bxeffect;

gate = Deferred::make();

// 1.x: both branches ran together, so the waiter was released.
// 2.0: hangs, because gate.await() blocks before gate.succeed() starts.
hangs = Effect::all( [ gate.await(), gate.succeed( "go" ) ] );

// 2.0: opt into concurrency for branches that coordinate with each other...
released = Effect::all( [ gate.await(), gate.succeed( "go" ) ], { concurrency: "unbounded" } );

// ...or order the branches so each one can finish.
ordered = Effect::all( [ gate.succeed( "go" ), gate.await() ] );
```

`mode: "accumulate"` keeps its meaning: it runs every item, at any concurrency,
and retains the failures in input order. The default `mode: "failFast"` at
concurrency 1 stops at the first failure and never starts the remaining items,
where 1.x had already started them all.

## Layer sharing

In 1.x, every `provide` of a Layer instance in one run shared a single build,
and the run released it when it ended. In 2.0, each `provide` forks the Layer
memo:

- **Nested provides reuse** the builds of enclosing provides, local Scopes and
  the runtime, including ManagedRuntime's application Layer.
- **Siblings build separately.** A provide's builds are private to it.
- **A provide releases its own builds when its program exits**, on every exit,
  in reverse order, before the outer Context is restored.
- Concurrent child Fibers under one provide still share one in-flight build.

An application with many sibling provides of one Layer, such as a datasource
Layer provided around each query, now opens one resource per provide:

```boxlang
import models.effect.Effect@bxeffect;

// 1.x: one connection for the whole run, released when the run ended.
report = loadCustomer( customerId ).provide( DatasourceLive )
	.flatMap( customer => loadOrders( customer ).provide( DatasourceLive ) )
	.flatMap( orders => loadInvoices( orders ).provide( DatasourceLive ) );
```

Provide once at the outer level so every step reuses one build. It is released
when the whole program exits:

```boxlang
import models.effect.Effect@bxeffect;

// 2.0: a single connection, shared by the nested steps and released at exit.
report = loadCustomer( customerId )
	.flatMap( customer => loadOrders( customer ) )
	.flatMap( orders => loadInvoices( orders ) )
	.provide( DatasourceLive );
```

For services that must live for the whole application, put the Layer in a
[ManagedRuntime](managed-runtime.md). Every run forks the runtime's private
memo, so the application Layer is still built once and shared by all runs and
their provides.

Two options restore isolation where you want it:

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.context.Layer@bxeffect;

// Build this Layer subtree from scratch, ignoring enclosing builds.
isolated = work.provide( DatasourceLive, { local: true } );

// Always rebuild this one Layer, even when an enclosing provide built it.
rebuilt = work.provide( Layer::fresh( DatasourceLive ) );
```

Two consequences of release-at-exit are worth checking in existing code:

- A service value used **after** the provide that built it exits may already be
  released. Return computed values from the provided program, not handles.
- A Fiber forked inside a provided program belongs to the enclosing Scope, not
  to the provide. Join it before the provide exits if it uses the provided
  services. See [Layer sharing](services-and-layers.md#layer-sharing).

## Smaller changes

- `Schedule.next` accepts an optional fifth argument, `startedAt`, which defaults
  to `nowMillis`. Code that calls `next` directly is unaffected, and the
  built-in `retry` and `repeat` drivers supply it.
- `provide` and `Layer.provide` accept an optional options struct. The only
  option is `local`, and it applies to Layers, not Contexts.
- Cleanup failures carry a mark that `Cause.isCleanup()` and `hasCleanup()`
  read. It changes no `kind()`, tree shape, `failures()` or `defects()`.

Everything else new in 2.0 is additive. See the
[CHANGELOG](../CHANGELOG.md) for the full list and the
[public API inventory](public-api.md) for where each feature is documented.

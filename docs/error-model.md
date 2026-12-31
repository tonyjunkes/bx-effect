# Expected Errors, Defects, and Exit

A failed Effect carries a `Cause` built from three kinds of leaf:

- `Fail` is an expected, recoverable domain failure. Create one with
  `Effect::fail( error )`, or map an ordinary exception into it with
  `Effect::try()`.
- `Die` is a defect. Exceptions thrown from `sync`, mappers, handlers, or async
  futures become defects; `Effect::die( defect )` creates one explicitly.
- `Interrupt` records cancellation of a Fiber.

Leaves compose sequentially and in parallel, so one Cause can hold several.
`failureCause.mapFailures( mapper )` transforms expected errors while
preserving defects, interruptions and tree structure. An `Exit` is either a success value or a Cause.

```boxlang
program = Effect::fail( { _tag: "UserNotFound", id: userId } )
	.catchTag( "UserNotFound", error => Effect::succeed( anonymousUser ) );
```

`Effect::fromExit( outcome )` lifts either Exit branch losslessly, and
`Effect::failCause( failureCause )` re-emits a complete Cause from `catchCause`
without rebuilding it.

For native asynchronous operations, use `tryBoxFuture` when rejection should
be recoverable or retryable:

```boxlang
requestProgram = Effect::tryBoxFuture(
	try: () => http( requestUrl ).get().timeout( 10 ).sendAsync(),
	catch: error => { _tag: "TransportError", message: error.message }
);
```

The factory runs on each execution, including retries. Ordinary factory throws
and rejected futures pass through the error mapper, which receives the
underlying exception rather than BoxLang's completion wrapper. A throwing
mapper or a factory returning something other than a native BoxFuture is a
defect. Native cancellation, including cancellation initiated outside the
Fiber, remains interruption, and fatal platform errors bypass the mapper.
`fromBoxFuture` treats ordinary rejection as a defect.

## Typed recovery

`catchAll`, `catchIf`, `catchTag`, `catchTags`, `orElse`, `tapError`, `retry`,
and `Stream.catchAll` follow one rule. `result`, `ignore`, and `retryOrElse`
compose them, and `catchDefect` applies its mirror image (see
[recovery operators](#recovery-operators)):

- A Cause that contains any `Die` skips the handler and propagates unchanged.
  Its expected failures stay `Fail`.
- A Cause that contains a failure retained from cleanup (`hasCleanup()`) also
  skips the handler and propagates unchanged, so a failed finalizer or release
  is never discarded (see [inspecting a Cause](#inspecting-a-cause)). That
  includes a Cause that is only a retained cleanup failure, such as a
  successful body followed by a failed release.
- Otherwise the handler receives the first primary `Fail` in left-to-right
  order. Other primary failures and interruptions in that Cause are consumed
  with it, so failures accumulated by `all( effects, { mode: "accumulate" } )`
  and a failure alongside an interruption are recoverable. `catchIf`,
  `catchTag`, and `catchTags` test only that first failure; when it does not
  match, the Cause propagates unchanged.
- A Cause that only holds interruptions is never handled.
- Recovery acts on the Cause value. It never clears the running Fiber's own
  pending interruption: when a handler consumes it, the interruption still takes
  effect at the next check. A handler that runs because of that interruption,
  such as one given to `catchCause`, can finish its own steps and collections,
  but a wait inside it, such as `sleep`, is still interrupted.
- `tapError` observes the same first failure and re-emits the unchanged Cause.
- `retry` retries the Causes the rule would handle, including `Fail` plus
  `Interrupt`; exhausted retries end with that `Fail` alone. A Cause with a
  defect or a retained cleanup failure is not retried.
- `mapError` maps every `Fail`, primary and cleanup, in place through
  `failureCause.mapFailures`, keeping defects, interruptions, cleanup marks, and
  order.

`catchCause` is the explicit way to handle a complete Cause, including
defects, interruption, and retained cleanup failures.

A ColdBox handler can validate every field, answer 400 with the first expected
failure, and still let a failed resource release reach the framework error
handler instead of answering 400:

```boxlang
signup = Effect::all( [
	validateName( rc.name ),
	validateEmail( rc.email )
], { mode: "accumulate" } )
	.flatMap( fields => saveSignup( fields ) )
	.map( saved => { status: 201, body: saved } )
	.catchAll( failure => Effect::succeed( { status: 400, body: failure } ) );

response = Effect::runSync( Effect::scoped( signup ) );
```

If the database connection behind `saveSignup` fails to release, the Cause
holds a retained cleanup failure, `catchAll` skips it, and `runSync` throws for
the framework error handler. To return every accumulated message, handle the
complete Cause with `catchCause` and read `cause.failures()`, checking
`cause.hasCleanup()` and `cause.isDefect()` first.

## Recovery operators

Four operators encode the typed recovery rule once, so application code does
not rebuild it by hand around `catchCause`:

- `result()` succeeds with `Result::success( value )` or
  `Result::failure( error )` for the first primary `Fail`. A Cause with a
  defect, a retained cleanup failure, or only interruption propagates unchanged.
- `ignore()` succeeds with null on success or on an expected failure. The same
  Causes propagate unchanged.
- `retryOrElse( policy, fallback )` is `retry( policy )` followed by
  `catchAll( fallback )`. The fallback receives the final expected failure and
  returns an Effect. A Cause that `retry` does not handle is neither retried nor
  passed to the fallback.
- `catchDefect( handler )` receives the first `Die` of a Cause that holds no
  retained cleanup failure. A pure expected failure, an interruption-only Cause,
  and a defect together with a retained cleanup failure (including a defect
  thrown by a finalizer) propagate unchanged; use `catchCause` for those.

A request boundary can answer expected failures with 4xx, turn a defect such as
a null in a mapper into a 500 with a correlation id, and still let a failed
release reach the framework error handler. A best-effort audit write after the
response uses `ignore()`, and a transient HTTP failure can fall back to a cached
copy:

```boxlang
fetchProfile = loadProfileFromApi( id )
	.retryOrElse( Schedule::recurs( 2 ), error => loadCachedProfile( id ) );

audited = fetchProfile
	.tap( profile => writeAuditLog( profile ).ignore() )
	.map( profile => { status: 200, body: profile } )
	.catchAll( failure => Effect::succeed( { status: 404, body: failure } ) )
	.catchDefect( defect => Effect::sync( () => {
		correlationId = createUUID();
		writeLog( text: "#correlationId#: #defect.message#", type: "error", log: "application" );
		return { status: 500, body: { correlationId: correlationId } };
	} ) );
```

Use `result()` for per-item outcomes in [Streams](streams.md#bounded-concurrent-mapping).
[Collection result mode](concurrency.md#collections) is stricter. It propagates
a Cause containing both a Fail and an Interrupt intact at collection level.

## Inspecting a Cause

`cause.reasons()` flattens the tree into its `Fail`, `Die`, and `Interrupt`
leaves in left-to-right order. It is a view over the same traversal as
`failures()` and `defects()`.

When cleanup fails after a primary outcome, BX Effect retains the cleanup
failure in sequence after it. Each such leaf reports `isCleanup()`, and
`cause.hasCleanup()` reports whether any leaf does. This covers finalizers,
releases, losers of `race`, `raceAll`, `raceFirst`, `raceAllFirst` and fail-fast `all`, a
`firstSuccessOf` alternative whose release fails, unjoined
children at shutdown, ManagedRuntime builds and close, Stream cursor close, and
concurrent `mapEffect` cleanup. The mark never changes `kind()`, the tree, or
the values from `failures()` and `defects()`. It survives `mapFailures` (and so
`mapError`), composition into larger Causes, and Exit round trips, and a
mapped cleanup failure is still reported only once.
Accumulation preserves the distinction between primary failures and cleanup.
Only the runtime marks cleanup leaves.

A request logger or ColdBox error handler can write the ordered leaves of a
failed run and list cleanup failures apart from the primary failure:

```boxlang
outcome = Effect::runSyncExit( program );
if ( outcome.isFailure() ) {
	primary = [];
	cleanup = [];
	for ( reason in outcome.cause().reasons() ) {
		entry = { kind: reason.kind() };
		if ( reason.isCleanup() ) {
			cleanup.append( entry );
		} else {
			primary.append( entry );
		}
	}
	writeLog( text: JSONSerialize( { primary: primary, cleanup: cleanup } ), type: "error", log: "application" );
}
```

`failures()` and `defects()` return flat arrays of values, but they drop
interruptions and the order between kinds, and cannot say where a failure came
from. `cause.pretty()` renders the whole tree as text for logs.

## Error tags

`catchTag` and `catchTags` match an expected error by its tag. BX Effect reads
the tag from the first source that applies:

1. An explicit `_tag` key or property, as in `{ _tag: "UserNotFound" }`.
2. An `@effectError( "Name" )` annotation on a BoxLang class.
3. The `type` of a thrown exception, such as `app.PaymentDeclined`.
4. The class name from the class metadata, such as `models.errors.OutOfStock`.
5. The native class name of any other value, such as `java.lang.StringBuilder`.

An explicit `_tag` therefore overrides an annotation on the same class. Put the
annotation on its own line directly above `class` in the error class's file.
It keeps the tag stable when the class moves or is renamed:

```boxlang
// UserNotFound.bx begins with: @effectError( "UserNotFound" )
program = Effect::fail( new UserNotFound( userId ) )
	.catchTag( "UserNotFound", error => Effect::succeed( anonymousUser ) );
```

`catchTags({ NotFound: handler, Unavailable: handler })` copies its handler
table at construction and invokes only the handler matching the tag. Keys use
BoxLang's case-insensitive struct lookup.

Tag matching applies only to expected failures. Defects and interruption keep
their channels even when a handler names their tag.

## Attempt, Result, and Exit

Use native `Attempt` for presence/absence and convert it with
`Effect::fromAttempt( value, onEmpty )`; do not use it to model defect detail.
Use `Result` for an expected outcome held as a value (`result()`,
`Effect::fromResult`), and `Exit` for a complete runtime outcome.

`runSync` returns the success value or throws `bxeffect.EffectFailureException`,
whose message is the rendered Cause. `runSyncExit` returns the Exit instead.
`runFuture` applies the same rule: it completes its native BoxFuture
successfully for an Effect success and exceptionally for an Effect failure. As
with every BoxFuture, `get()` wraps that failure in BoxLang's native execution
exception; the underlying failure is `bxeffect.EffectFailureException`. Use
`runFutureExit` when a future should always resolve to an `Exit` instead.

## Missing services

Resolving an unprovided `ServiceTag` is a defect,
`bxeffect.context.MissingServiceException`, not an expected error. See
[services and Layers](services-and-layers.md#missing-and-optional-services).

## Exception types

BX Effect throws custom exception types of the form
`bxeffect[.<namespace>].<DescriptiveName>Exception`:

| Area | Examples |
| --- | --- |
| Core and shared exceptions | `bxeffect.InvalidDeferredOutcomeException`, `bxeffect.EffectFailureException`, `bxeffect.ScopeClosedException` |
| Invalid Ref updates | `bxeffect.InvalidRefModificationException` when a `modify` or `modifyEffect` function does not produce `[ result, next ]`, raised lazily as a defect |
| Empty racing arrays | `bxeffect.EmptyRaceAllException`, `bxeffect.EmptyRaceAllFirstException`, `bxeffect.EmptyFirstSuccessException`, thrown when the program is built |
| Invalid messages | `bxeffect.InvalidQueueValueException`, `bxeffect.InvalidPubSubValueException` for null writes, raised lazily as defects |
| Durations and time units | `bxeffect.InvalidDurationException`, `bxeffect.InvalidTimeUnitException`, also thrown by `TestClock` |
| Context and service tags | `bxeffect.context.MissingServiceException`, `bxeffect.context.InvalidServiceTagException` |
| Observability | `bxeffect.observability.InvalidLoggingObserverLevelException`, `bxeffect.observability.InvalidLoggingObserverTargetException` |

These are exception types, not expected errors. Expected error values and
their tags, including `QueueShutdown`, `PubSubShutdown`,
`SubscriptionShutdown`, and `ManagedRuntimeClosed`, travel in the `Fail`
channel. Application-provided exception types are preserved as supplied.

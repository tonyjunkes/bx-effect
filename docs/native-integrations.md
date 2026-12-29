# Native BoxLang Integration Recipes

Keep HTTP, validation, JDBC, caching, files and scheduling in BoxLang. Use
one Effect to coordinate retries, concurrent steps and lifetime boundaries.
The [tested examples](https://github.com/tonyjunkes/bx-effect/tree/main/examples)
are application code. Copy the recipes you need and adjust the imports.

## Import a file in batches

The [record import](https://github.com/tonyjunkes/bx-effect/blob/main/examples/native/ImportRecords.bx)
reads one positive integer per line. It validates each line into a `Result`
and reports rejected rows by line number. For each valid ID, the application
fetches a JSON document with an integer `id` to insert into `records(id)`.
Supply a file path, a configured datasource and the base URL for the lookup.

```boxlang
import examples.native.FetchJson;
import examples.native.ImportRecords;
import examples.native.ReadLines;
import models.effect.Effect@bxeffect;

importRows = ImportRecords::from(
	lines: ReadLines::from( path ),
	datasourceName: "applicationDB",
	fetchRecord: id => FetchJson::get( baseUrl & "/" & id ),
	reportInvalid: error => Effect::sync( () => println( "Rejected row " & error.rowNumber ) ),
	concurrency: 4,
	batchSize: 100
);

outcome = Effect::runSyncExit( importRows );
```

At most four lookups run at once. Only `HttpTransportError` triggers a retry,
with a 250 ms wait and up to two retries per lookup. The import preserves
input order and saves each batch in one [synchronous transaction](#jdbc-and-transactions).
Normal completion flushes the last partial batch. Earlier commits survive
a later failure. Cancellation stops admission
and awaits active work before closing the reader. If processing and close
both fail, inspect `outcome.cause().reasons()` for both. For a live Queue,
[batch by size or time](streams.md#batch-by-size-or-time).

## Logging observer

To write runtime diagnostics to an existing BoxLang logger, pass
`LoggingObserver` as the runtime observer; see the
[native logger adapter](observability.md#native-logger-adapter).

## BoxCache

Provide the existing `ICacheProvider` as a service and keep native `Attempt`,
TTLs, stores, eviction, async access, and statistics:

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

CacheProvider = ServiceTag::of( "app/CacheProvider" );
CacheLive = Layer::effect(
	CacheProvider,
	Effect::sync( () => cache( "default" ) )
);

cachedUser = Effect::service( CacheProvider ).flatMap( provider =>
	Effect::fromAttempt(
		provider.get( "user:#userId#" ),
		() => { _tag: "CacheMiss", key: "user:#userId#" }
	)
);

loadedUser = Effect::service( CacheProvider ).flatMap( provider =>
	Effect::sync( () => provider.getOrSet(
		"user:#userId#",
		() => loadUser( userId ),
		60
	) )
);
```

When the cache is an optional enrichment, read it with `Effect::serviceOption`.
An absent provider degrades to the loader instead of raising a wiring defect:

```boxlang
userLookup = Effect::serviceOption( CacheProvider ).flatMap( provider =>
	provider.isPresent()
		? Effect::sync( () => provider.get().getOrSet( "user:#userId#", () => loadUser( userId ), 60 ) )
		: Effect::sync( () => loadUser( userId ) )
);
```

For async lookup, use `Effect::fromBoxFuture(() => provider.getAsync(key))` and
then `Effect::fromAttempt`. `getOrSet` returns the value directly, so it
belongs inside a lazy `sync` with a synchronous native value loader. Native
BoxCache coordinates concurrent loads for a key. Numeric TTLs are in seconds;
`60` is one minute, and `0` makes an entry eternal. Expiration, idle timeout,
eviction, and provider-specific loading behavior remain native policies.
For a value needed several times within one run only, with no expiry or sharing
across requests, use the in-run memo [`cached()`](concurrency.md#cached).
See the [BoxCache provider API](https://boxlang.ortusbooks.com/boxlang-framework/caching/boxcache-provider)
and the [tested loading recipe](https://github.com/tonyjunkes/bx-effect/blob/main/examples/native/CachedLookup.bx).

## Input validation

Use native validators to make an application-specific expected error:

```boxlang
validatedEmail = Effect::suspend( () =>
	isValid( "email", submittedEmail )
		? Effect::succeed( submittedEmail )
		: Effect::fail( { _tag: "InvalidEmail", message: "A valid email is required" } )
);

accepted = validatedEmail.catchTag( "InvalidEmail", error => handleInvalidEmail( error ) );
```

Validation runs when the Effect runs. A validation failure is an expected
`Fail`; exceptions thrown by subsequent mapping or application code remain
defects. The [user-input recipe](https://github.com/tonyjunkes/bx-effect/blob/main/examples/native/UserValidation.bx)
checks payload shape, required email, and whole-number age using native APIs,
returning `{ _tag: "InvalidUser", errors }` for invalid input. See
[isValid](https://boxlang.ortusbooks.com/boxlang-language/reference/built-in-functions/decision/isvalid).

## HTTP

Keep request creation lazy by putting `sendAsync()` inside `tryBoxFuture`.
Map transport failures into an application error and classify HTTP statuses
separately:

```boxlang
requestProgram = Effect::tryBoxFuture(
	try: () => http( requestUrl ).get().timeout( 10 ).throwOnError( false ).sendAsync(),
	catch: error => { _tag: "HttpTransportError", message: error.message }
)
	.flatMap( response => response.statusCode >= 200 && response.statusCode < 300
		? Effect::succeed( response )
		: Effect::fail( {
			_tag : "HttpStatusError",
			status : response.statusCode
		} )
	);
```

Cancellation is best effort through the active native future; the native
client decides whether an in-flight network request can be stopped. BX Effect
adds no request, response, header, or middleware hierarchy. See BoxLang's
[HTTP client guide](https://boxlang.ortusbooks.com/boxlang-framework/http-calls).

The [FetchJson recipe](https://github.com/tonyjunkes/bx-effect/blob/main/examples/native/FetchJson.bx) adds lazy JSON decoding
with separate transport, status, and invalid-JSON tags. For example:

```boxlang
import examples.native.FetchJson;
import models.effect.Schedule@bxeffect;

// Copy FetchJson into your application and adjust its import path.
document = FetchJson::get( requestUrl ).retry( Schedule::recurs( 2 ).whileInput(
	error => error._tag == "HttpTransportError"
		|| ( error._tag == "HttpStatusError" && error.status >= 500 )
) );
```

To serve a cached copy once the retries are spent, use `retryOrElse` in place of
`retry`. The fallback receives the final expected failure; a defect or retained
cleanup failure is neither retried nor handed to it:

```boxlang
document = FetchJson::get( requestUrl ).retryOrElse(
	Schedule::recurs( 2 ),
	error => Effect::sync( () => cacheGet( "document:" & requestUrl ) )
);
```

### Honoring Retry-After

FetchJson reports status failures as `{ _tag: "HttpStatusError", status }`. To
retry politely, copy it and carry the server's `Retry-After` seconds on the
error. BoxLang's HTTP result exposes headers as `responseHeader`:

```boxlang
retryAfterSeconds = ( response ) => {
	var headers = response.responseHeader ?: {};
	var raw = structKeyExists( headers, "Retry-After" ) ? headers[ "Retry-After" ] : "";
	return isNumeric( raw ) ? raw : 0;
};

statusFailure = ( response ) => {
	_tag : "HttpStatusError",
	status : response.statusCode,
	retryAfterSeconds : retryAfterSeconds( response )
};
```

Use `statusFailure( response )` in place of the status failure in the copied
recipe. A schedule then adds the requested wait to its own backoff and gives up
when the total budget is spent:

```boxlang
import examples.native.FetchJson;
import models.effect.Schedule@bxeffect;

policy = Schedule::exponential( 200 )
	.maxDelay( 10, "seconds" )
	.addDelay( ( recurrence, error ) =>
		error._tag == "HttpStatusError" && structKeyExists( error, "retryAfterSeconds" )
			? error.retryAfterSeconds * 1000
			: 0
	)
	.whileInput( error => error._tag == "HttpTransportError"
		|| ( error._tag == "HttpStatusError" && ( error.status == 429 || error.status >= 500 ) ) )
	.upTo( 1, "minute" );

document = FetchJson::get( requestUrl ).retry( policy );
```

If the final delay would reach or exceed the one-minute budget, the runtime
skips the wait and returns the failure. It checks again on waking. An active
request may finish later. Set a deadline on the native client and use
`timeout` to request cooperative interruption and await cleanup.

## JDBC and transactions

Supply a configured datasource name through Tags and Layers. The native pool
then owns connection management for each operation:

```boxlang
DatabaseName = ServiceTag::of( "app/DatabaseName" );
DatabaseLive = Layer::succeed( DatabaseName, "applicationDB" );

records = Effect::service( DatabaseName ).flatMap( name =>
	Effect::try(
		try: () => queryExecute(
			"SELECT id FROM records WHERE id = :id",
			{ id: { value: 1, sqltype: "integer" } },
			{ datasource: name }
		),
		catch: error => { _tag: "DatabaseError", message: error.message }
	)
);
```

Keep a complete native transaction inside one synchronous Effect:

```boxlang
saved = Effect::suspend( () => {
	try {
		transaction datasource="applicationDB" {
			queryExecute( "INSERT INTO records (id) VALUES (:id)",
				{ id: { value: firstId, sqltype: "integer" } }, { datasource: "applicationDB" } );
			queryExecute( "INSERT INTO records (id) VALUES (:id)",
				{ id: { value: secondId, sqltype: "integer" } }, { datasource: "applicationDB" } );
		}
	} catch ( database error ) {
		return Effect::fail( { _tag: "DatabaseError", message: error.message } );
	}
	return Effect::succeed( 2 );
} );
```

The exception leaves the native block before it is mapped, so rollback finishes
before the expected error is returned. The typed catch maps database exceptions;
other thrown values remain defects. See the
[tested write recipe](https://github.com/tonyjunkes/bx-effect/blob/main/examples/native/SaveRecords.bx).

Nested synchronous Effect work can use the surrounding native transaction.
`runSync` throws on failure, which lets the native block roll back.
`runSyncExit` returns a value: when that value is failure, call native
`transactionRollback()` explicitly before leaving the block. Returning an `Exit`
or a failed Effect description by itself does not tell JDBC to roll back.

Async Effect work, such as a forked Fiber or a concurrent `all`, runs on
another thread with its own connection manager, so its queries are outside the
caller's transaction and can commit independently of a rollback. Keep
transaction work sequential within its synchronous native block. For partial
rollback, use an explicit native savepoint; implicit nested-block behavior
depends on native runtime configuration.

Effect interruption and timeout are cooperative. Non-cooperative synchronous
transaction work can commit before the runtime observes its pending
interruption. An interrupted Exit alone therefore does not prove rollback.
Use native query/client deadlines and an explicit transaction failure path when
the operation requires database abort semantics. BX Effect owns no connection
pool or transaction manager. See the
[native transaction guide](https://boxlang.ortusbooks.com/boxlang-framework/jdbc/transactions).

## WireBox and ColdBox

WireBox and ColdBox are optional application integrations. Import static APIs
such as `Effect` and `Layer` directly; explicitly map a runtime instance:

```boxlang
map( "BXEffectRuntime" ).toValue( managedRuntime );
```

The runnable [binder](https://github.com/tonyjunkes/bx-effect/blob/main/examples/wirebox/config/EffectBinder.bx)
creates one lazy `ManagedRuntime` per injector. Its application Layer
resolves the WireBox singleton on the first runtime run; creating or resolving
the runtime itself builds no services:

```boxlang
var container = getInjector();
var live = Layer::effect(
	ServiceTag::of( "example/GreetingService" ),
	Effect::sync( () => container.getInstance( "GreetingService" ) )
);
map( "BXEffectRuntime" ).toValue( ManagedRuntime::make( live ) );
```

WireBox owns the supplied service; this Layer does not acquire or close it.
Use thread-safe services when concurrent runs share them. Keep request values
and request-scoped services out of application-lived Layers: build a fresh
program for each request, as the injected
[GreetingAction](https://github.com/tonyjunkes/bx-effect/blob/main/examples/wirebox/models/GreetingAction.bx)
does. Its `program(name)` method returns a lazy Effect. The standalone job
calls `runSyncExit` to inspect the outcome. The ColdBox handler maps success
and `InvalidName` to HTTP responses before calling the injected runtime's
`runSync` once. The singleton action keeps request data in method locals.
For independent per-run Layers, an explicitly mapped `new EffectRuntime()` is
also valid; use ManagedRuntime when service builds should be shared across runs.

For standalone WireBox, the [job entry point](https://github.com/tonyjunkes/bx-effect/blob/main/examples/wirebox/index.bxs)
owns its injector and calls `shutdown()` in `finally`. For an application-lived
injector, create it once at startup and shut it down at application end.
The binder's native `onShutdown(injector)` convention closes its runtime before
WireBox stops its infrastructure. Do not shut down the injector after each web
request. See [WireBox mapping destinations](https://wirebox.ortusbooks.com/configuration/mapping-dsl/mapping-destinations).

The [ColdBox application](https://github.com/tonyjunkes/bx-effect/tree/main/examples/coldbox)
uses that binder through `variables.wirebox.binder` in its configuration and
forwards native application events to ColdBox's bootstrap. An application
interceptor closes the runtime at `onColdBoxShutdown`, before ColdBox tears down
services, CacheBox, executors, and WireBox. This covers native reinitialization
as well as application end. Binder shutdown remains an idempotent fallback for
the runtime. BX Effect installs no framework interceptor itself.

Close waits for active Effect finalization before framework services disappear.
After reinit, new requests resolve a fresh runtime. References retained by older
requests still point to their closed runtime and reject further runs.
Non-cooperative work can delay shutdown; use native I/O deadlines where needed.
The handler maps the specific expected `InvalidName` error to HTTP 400 and lets
other failures reach ColdBox's error handling. Configure
`BX_EFFECT_REINIT_PASSWORD` if using the example's reinit endpoint; otherwise
the example generates a random password. See the framework's
[interceptor documentation](https://coldbox.ortusbooks.com/the-basics/interceptors).

When adapting the examples, install the framework dependencies in your
application and adjust the class paths and application mapping. The ColdBox
handler writes JSON with native BoxLang `header` and `content` components and
calls `event.noRender()`.

## Scheduled tasks

Let BoxLang Scheduler own calendar recurrence. A task callback should execute
one explicit runtime boundary and record its Exit:

```boxlang
scheduler.task( "refresh-search-index" )
	.call( () => {
		var taskExit = application.effectRuntime.runSyncExit( refreshIndex() );
		if ( taskExit.isFailure() ) {
			logger.error( taskExit.cause().pretty() );
		}
		return taskExit;
	} )
	.every( 15, "minutes" );
```

Use BX Effect `Schedule` only for retry/repeat inside one run; `Schedule::cron` aligns
those in-run waits to a calendar but never registers a task. See BoxLang's
[Scheduled Tasks guide](https://boxlang.ortusbooks.com/boxlang-framework/asynchronous-programming/scheduled-tasks).

## Files

Use `acquireRelease` for a handle and keep native file operations:

```boxlang
contents = Effect::acquireRelease(
	Effect::try(
		try: () => fileOpen( path, "read" ),
		catch: error => { _tag: "FileOpenError", message: error.message }
	),
	handle => Effect::sync( () => fileClose( handle ) )
).flatMap( handle => Effect::sync( () => fileRead( handle ) ) );
```

For many values, build a `Stream::acquireRelease` source around the handle so
early termination closes it. BX Effect adds no filesystem or path service.

The [ReadLines recipe](https://github.com/tonyjunkes/bx-effect/blob/main/examples/native/ReadLines.bx) opens one native reader
per consumption and releases it on early termination. Given an existing path:

```boxlang
import examples.native.ReadLines;

firstHundred = ReadLines::from( path ).take( 100 ).runCollect();
println( Effect::runSync( firstHundred ) );
```

Use `runForEach` to process a large file incrementally. Add explicit concurrent
`mapEffect` for independent I/O per line; the source handle remains owned until
admitted work and cleanup finish.

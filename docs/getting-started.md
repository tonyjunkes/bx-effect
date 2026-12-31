# Your first workflow

[Install BX Effect](../README.md#installation), then import the classes you
use from the activated `bxeffect` module. A request can parse native JSON,
validate the result and choose a response in one program.

```boxlang
import models.effect.Effect@bxeffect;

function readProfile( body ) {
	return Effect::try(
		try: () => jsonDeserialize( body ),
		catch: error => { _tag: "InvalidJSON" }
	).flatMap( profile =>
		isStruct( profile ) && structKeyExists( profile, "name" )
			? Effect::succeed( profile.name )
			: Effect::fail( { _tag: "MissingName" } )
	);
}

program = readProfile( '{"name":"Ada"}' )
	.map( name => "Hello, " & name )
	.catchTag( "MissingName", error => Effect::succeed( "Hello, guest" ) );

outcome = Effect::runSyncExit( program );
if ( outcome.isSuccess() ) {
	println( outcome.value() );
} else {
	println( outcome.cause().pretty() );
}
```

This prints `Hello, Ada`. Try `'{}'` for the greeting fallback and
`'invalid'` for a failed Exit. Only the missing-name error matches that
handler. [Errors and outcomes](error-model.md) explains how to handle
expected errors while preserving defects, interruption and failed cleanup.

## Compose steps

An Effect is an immutable description. Each call to a runtime executes it
again. Keep ordinary data transformations in BoxLang functions.

| Call | What happens on success |
| --- | --- |
| `program.map( fn )` | Return the value of `fn( value )`. |
| `program.flatMap( fn )` | Run the Effect returned by `fn( value )` in the same workflow. |
| `program.andThen( nextEffect )` | Run an independent Effect and return its result. |
| `program.tap( fn )` | Run the Effect returned by `fn( value )` and keep the original value if it succeeds. |

BoxLang evaluates arguments immediately. In `save.andThen( notify() )`,
`notify()` must **build** an Effect. Defer a call that performs work with
`Effect::sync( () => notify() )`, or use `Effect::suspend` to defer building
a whole Effect. A failure skips subsequent success steps.

## Run at the application boundary

| Call | Result |
| --- | --- |
| `Effect::runSync( program )` | Value or a thrown `bxeffect.EffectFailureException` |
| `Effect::runSyncExit( program )` | Exit containing the value or full Cause |
| `Effect::runFuture( program )` | Native BoxFuture of the value, completed exceptionally on failure |
| `Effect::runFutureExit( program )` | Native BoxFuture of an Exit |
| `Effect::runFork( program )` | A [Fiber](concurrency.md) you can inspect, join or interrupt |

Choose one boundary for the workflow. Calling a runner from a mapper creates
a separate run with its own Scope. Use `flatMap` to keep the work together.
An [EffectRuntime](public-api.md#execution) configures an executor, clock or
observer. A [ManagedRuntime](managed-runtime.md) also shares application
services across runs.

In production, consider `"trustedCache": true` in `boxlang.json`. BoxLang then
stops checking source files for changes each time code uses an imported class,
which can halve the overhead of small Effects. Restart to load changed code.

## Adopting incrementally

Start with one unreliable operation. Wrap a native function with `Effect::try`
or a BoxFuture factory with `Effect::tryBoxFuture`. Map errors where you can
classify them. Retry only transient failures of operations safe to repeat.
Keep deadlines on the native client.

Use [collections](concurrency.md#collections) for a finite batch or a
[Stream](streams.md) for a file or live feed. The [integration recipes](native-integrations.md)
show how to keep existing database transactions, caches and application hooks.

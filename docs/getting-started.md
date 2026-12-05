# Getting Started

[Install](../README.md#installation) BX Effect as a BoxLang module; the selected
runtime must register and activate it. Then import public classes from the
module mapping:

```boxlang
import models.effect.Effect@bxeffect;
```

The `@bxeffect` suffix resolves the class from the BX Effect module. The module
creates no global `Effect` alias, so import the class in each source file that
uses it; after import, static calls work as usual:

```boxlang
program = Effect::succeed( "ready" );
value = Effect::runSync( program );
```

`Effect`, `Cause`, `Exit`, `Result`, `Schedule`, `Context`, and `Layer` are
static/value APIs, not services for WireBox to instantiate. Applications may
explicitly map a runtime instance and provide container-owned services through
Layers. See the [WireBox and ColdBox recipes](native-integrations.md#wirebox-and-coldbox).

Effects are lazy descriptions. Nothing runs until a runtime boundary such as
`runSyncExit`:

```boxlang
program = Effect::try(
	try: () => JSONDeserialize( '{"name":"Ada"}' ),
	catch: error => { _tag: "InvalidUserData", message: error.message }
);

outcome = Effect::runSyncExit( program );
if ( outcome.isSuccess() ) {
	println( outcome.value().name ); // Ada
} else {
	println( outcome.cause().pretty() );
}
```

Use `runSync` when a failed program should throw `bxeffect.EffectFailureException`. Use
`runSyncExit` when both success and failure should remain values. For an async
boundary, use `runFuture` or `runFutureExit`, both of which return a native
BoxFuture.

For expected errors from native async work, use `tryBoxFuture`; for bounded
collections, use `forEach(values, mapper, { concurrency: N })`. Streams also
offer explicit concurrent `mapEffect`. Continue with the [error model](error-model.md),
[concurrency](concurrency.md), or [stream guide](streams.md) for complete examples
and ownership details.

## Adopting incrementally

Start at a boundary; an application does not need to be rewritten.

```boxlang
// Before
try {
	return service.fetch( id );
} catch ( any error ) {
	return fallback;
}

// After
return Effect::try(
	try: () => service.fetch( id ),
	catch: error => { _tag: "FetchFailed", cause: error }
).orElse( Effect::succeed( fallback ) );
```

Wrap nullable APIs with native `Attempt` and `Effect::fromAttempt`, manual
try/finally resources with `acquireRelease`, and existing BoxFuture pipelines
with `fromBoxFuture`. Existing BoxLang caches, logging, schedulers, and
executors remain the platform facilities to use.

If you are upgrading from 1.x, follow the [migration guide](migrating-to-2.0.md).

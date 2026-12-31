# Services and Layers

Use a service tag to name a dependency. A program can read the same tag
whether a test supplies a stub or the application opens a client.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.context.Context@bxeffect;
import models.effect.context.Layer@bxeffect;
import models.effect.context.ServiceTag@bxeffect;

Catalog = ServiceTag::of( "app/Catalog" );
lookup = Effect::service( Catalog ).flatMap( client =>
	Effect::try(
		try: () => client.find( 11 ),
		catch: error => { _tag: "LookupFailed", message: error.message }
	)
);

stub = { find: id => { id: id, name: "Pencil" } };
testProgram = lookup.provideService( Catalog, stub );
```

Tags compare by key using BoxLang's case-insensitive key rules. `key()`
preserves the supplied spelling. To supply several existing values, start
with `Context::empty()`, call `add(tag, value)` for each, then use
`program.provide(bindings)`. Contexts are immutable. These calls change
visibility only. The original owner still closes the supplied objects.

## Acquire a service

Pass an acquisition Effect to `Layer::effect`. Here `openCatalog()` is an
application function that returns a client.

```boxlang
live = Layer::effect( Catalog, Effect::acquireRelease(
	Effect::sync( () => openCatalog() ),
	client => Effect::sync( () => client.close() )
) );

item = Effect::runSync( lookup.provide( live ) );
```

`lookup.provide( live )` creates a Scope for this workflow. On every exit,
the Scope stops and awaits ordinary children, then releases local resources
before the services built here. Releases run once in reverse acquisition
order, and a failure does not prevent later releases. A worker Fiber that a
service starts while it is built keeps running until the workflow's children
and local resources have finished, then stops before its service is released.

The outer Context is restored before the next step or outer recovery. Return
the item, since the client has closed by the time the caller receives it.

Use `Layer::succeed(tag, value)` for a ready-made service. To let a later
recipe read or override an earlier service, combine recipes in declaration
order with `Layer::merge( [ settingsLive, clientLive ] )`. Supply dependencies
in the order they are needed. The runtime does not infer them from closures.

## Layer sharing

Sharing follows the Layer instance and its owner. Reuse the same recipe
object to share a build.

```boxlang
// Both lookups use one client. The outer provide closes it.
shared = lookup.zip( lookup.provide( live ) ).provide( live );

// Each lookup opens and closes its own client.
separate = lookup.provide( live ).zip( lookup.provide( live ) );
```

- Nested provides reuse enclosing builds, including application services.
  Siblings keep their own builds private.
- Concurrent waiters under one owner share construction. If it fails, current
  waiters see the failure and later work can retry.
- `lookup.provide( live, { local: true } )` ignores enclosing builds for the
  whole recipe. Nested provides can still reuse the resulting services.
- `lookup.provide( Layer::fresh( live ) )` rebuilds the wrapped recipe and its
  dependencies on every provision.
- Reuse contributes only the bindings an earlier build supplied. Overriding a
  setting does not recompute a client built from the old setting. Use a fresh
  recipe when the client must change too.

A [Stream](streams.md#provide-services-for-one-consumption) keeps its Layer
through source close. A [ManagedRuntime](managed-runtime.md) owns application
services across runs. An outer [forkIn](resources.md#forking-into-an-outer-scope)
or FiberSet member uses its owner's bindings, as does [cached work](concurrency.md)
owned by an enclosing Scope. If the temporary Layer supplied the only
binding for a required tag, the outer worker gets a missing-service defect.
Pass durable data to the worker and look up its services there.

## Missing and optional services

A missing service is a defect (`bxeffect.context.MissingServiceException`),
because it indicates an unprovided application dependency. The message names the
requested tag and the tags available in that Context, and the exception's
`extendedInfo` holds them as `requestedTag` and a sorted `availableTags` array.

Use `Effect::serviceOption( tag )` for a service the program can run without. It
succeeds with a native `Attempt`, present when the tag is bound in the current
Context and empty otherwise, and never raises the missing-service defect.
Context is read at execution time, so nested `provide` boundaries restore as for
`Effect::service`. A BoxLang `Attempt` cannot hold `null`, so a service bound
to `null` reads as absent; bind a non-null value, such as a no-op implementation,
when the program must tell the two apart.

```boxlang
Metrics = ServiceTag::of( "app/Metrics" );

handled = Effect::serviceOption( Metrics ).flatMap( metrics =>
	handleRequest().tap( response => metrics.isPresent()
		? Effect::sync( () => metrics.get().count( "requests" ) )
		: Effect::succeed( null )
	)
);
```

A Layer can provide the optional service in production while tests omit it. Use
`Effect::service` when the dependency is required, so a wiring mistake fails
with the tag diagnostics above.

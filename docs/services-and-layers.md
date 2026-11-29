# Services and Layers

Use a `ServiceTag` as the stable identity for a service and provide concrete
values with a `Context` or a `Layer`.

```boxlang
Database = ServiceTag::of( "app/Database" );

DatabaseLive = Layer::effect(
	Database,
	Effect::sync( () => datasource.getConnection() )
);

query = Effect::service( Database )
	.map( db => db.query( "select 1" ) )
	.provide( DatabaseLive );
```

Contexts are immutable by contract: provisioning copies the service map and
restores the surrounding context across success and failure. `Layer.merge`
builds in declaration order, so a later Layer can consume an earlier service.

Within one runtime Scope, providing the same `Layer` instance more
than once reuses its output bindings. Concurrent child Fibers share one in-flight
build as well: the first builder publishes its completed outputs to the other
waiters. A successful build remains memoized through that Scope's closure; a
failed build is delivered to current waiters and removed so a later provision
can retry. Shared scoped acquisition and release therefore happen once at the
owning Scope. Separate Layer instances and independent runtime executions
remain independent; this is not a process-wide service cache.

`Effect::scoped(program)` starts a fresh local Scope and Layer memo. Children
inside it share local builds, and a later local Scope rebuilds the same Layer
instance rather than reusing a released service. Closing restores the outer
memo. Inherited services are available without rebuilding or transferring their
ownership:

```boxlang
localServices = Effect::scoped( work.provide( DatabaseLive ) );
outerServices = Effect::scoped( work ).provide( DatabaseLive );
```

The first form releases the built service before following work; the second
builds it in the outer Scope, so it stays alive until that Scope closes. The
same rule preserves application-owned services inherited from ManagedRuntime.

Memoized outputs are merged into each caller's own input Context, so an
unrelated service from the first caller cannot overwrite a later caller's
binding. A custom builder still returns a Context through `build(baseContext)`.
Use immutable `Context.add` and `Context.merge` to produce bindings: explicit
writes count as outputs even when their values equal an input binding. Unchanged
inherited entries are not outputs. A dependency-dependent output keeps the value
computed by the first build; use separate Layer instances for separate builds.

A missing service is a defect (`bxeffect.context.MissingServiceException`), because it indicates
an unprovided application dependency. Its error detail includes the requested
tag and a sorted list of tags available in that Context, which makes wiring
mistakes diagnosable without inventing a Layer dependency graph.

Use `Effect::serviceOption( tag )` for a service the program can run without. It
succeeds with a native `Attempt`, present when the tag is bound in the current
Context and empty otherwise, and never raises the missing-service defect.
Context is read at execution time, so nested `provide` boundaries restore as for
`Effect::service`. A service bound to `null` reads as absent.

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
`Effect::service` when the dependency is required: WireBox also throws for an
unmapped name, and the defect keeps its tag diagnostics.

`Layer.merge` is intentionally an ordered recipe, not a declared dependency
graph: later Layers can consume services from earlier ones. BX Effect does not
attempt to infer dependency cycles from arbitrary builder closures. Graph
diagnostics require an explicit future Layer-dependency API.

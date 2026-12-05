# Services and Layers

Use a `ServiceTag` as the stable identity for a service and provide concrete
values with a `Context` or a `Layer`.

```boxlang
Database = ServiceTag::of( "app/Database" );

DatabaseLive = Layer::scoped( Database, Effect::acquireRelease(
	Effect::sync( () => datasource.getConnection() ),
	( db ) => Effect::sync( () => db.close() )
) );

query = Effect::service( Database )
	.map( db => db.query( "select 1" ) )
	.provide( DatabaseLive );
```

Tags compare by their key using BoxLang's native key rules, so
`ServiceTag::of( "app/Database" )` and `ServiceTag::of( "APP/DATABASE" )` name
the same service. `key()` returns the spelling you supplied.

Build Layers with:

- `Layer::succeed( tag, value )` for a value you already have.
- `Layer::effect( tag, effect )` for a service an Effect computes when the
  Layer is built. The Effect can read services built by earlier Layers.
- `Layer::scoped( tag, effect )` for a resource. It behaves like
  `Layer::effect`; the Effect must register its own release with
  `acquireRelease`, and the release runs when the owning provide exits.
- `Layer::merge( [ ... ] )` to combine Layers. It is an ordered recipe, not a
  declared dependency graph: Layers build in declaration order, so a later
  Layer can consume, or override, an earlier service. BX Effect does not infer
  dependencies or detect cycles in builder closures.

`provide( context )` supplies ready-made bindings and `provideService( tag,
service )` adds one. Contexts are immutable: provisioning copies the service
map and restores the surrounding Context on every exit.

## Layer sharing

Builds are shared by `Layer` instance identity. Each `provide` forks the Layer
memo:

- **Nested provides reuse.** A provide reuses the builds of enclosing provides,
  of a local Scope, and of the runtime, including ManagedRuntime's application
  Layer.
- **Siblings build separately.** A provide's own builds are private to it and
  are never written back to its parent, so two sibling provides of the same
  Layer build two copies.
- **Release on exit.** A provide's own builds are released when the provided
  Effect exits, on success, failure, defect and interruption, in reverse
  acquisition order and before following work. The outer Context is then
  restored. A release failure is retained after the primary outcome, and the
  remaining releases still run.
- **In-flight sharing.** Concurrent child Fibers under one provide share its
  in-flight builds: the first builder publishes its outputs to the other
  waiters. A failed build is delivered to current waiters and removed, so a
  later provide can retry.

```boxlang
Tenant = ServiceTag::of( "app/TenantDatasource" );
TenantLive = Layer::scoped( Tenant, Effect::acquireRelease(
	Effect::sync( () => tenantPool.open( tenantId ) ),
	( datasource ) => Effect::sync( () => datasource.close() )
) );

// Nested provides reuse the outer connection: one build, released at exit.
report = Effect::all( [
	Effect::service( Tenant ).provide( TenantLive ),
	Effect::service( Tenant )
] ).provide( TenantLive );

// Siblings get separate connections, each released when its provide exits.
audit = Effect::service( Tenant ).provide( TenantLive )
	.zip( Effect::service( Tenant ).provide( TenantLive ) );
```

Two options opt out of sharing:

- `provide( layer, { local: true } )` builds the whole Layer subtree from
  scratch and ignores enclosing builds. Provides nested inside it can still
  reuse its builds. Tests use it to build an isolated pool without touching the
  runtime's.
- `Layer::fresh( layer )` wraps a Layer so that every provision rebuilds it and
  its subtree, even when an enclosing provide built the same Layer.

```boxlang
isolated = Effect::service( Tenant ).provide( TenantLive, { local: true } );
rebuilt = Effect::service( Tenant ).provide( Layer::fresh( TenantLive ) );
```

A Fiber forked by the provided program belongs to the enclosing Scope, not to
the provide. If it uses provided services, join it before the provide exits.
After the provide exits, a later provide from that Fiber rebuilds instead of
reusing the released service. A Fiber forked with `forkIn` into the enclosing
Scope, or started by a `FiberSet` owned by it, never reuses the provide's
builds: it can outlive the provide, so a provide inside it builds its own copy.

This is not a process-wide service cache. Independent runtime executions build
independently. WireBox scopes and JDBC datasource pooling decide how long an
object lives, but they aren't tied to an Effect Scope, a release order or
finalizers. Use them for process-wide pooling, and use Layers for services whose
release must follow a program's lifetime. To share one build across many runs,
use a [ManagedRuntime](managed-runtime.md).

`Effect::scoped(program)` starts a fresh local Scope and Layer memo. Provides
inside it fork from that memo, and a later local Scope rebuilds the same Layer
instance rather than reusing a released service. Inherited services are
available without rebuilding or transferring their ownership:

```boxlang
localServices = Effect::scoped( work.provide( DatabaseLive ) );
outerServices = Effect::scoped( work ).provide( DatabaseLive );
```

Both forms release the built service when its provide exits. In the first form,
that happens inside the local Scope; in the second, the provide encloses the
local Scope, so the service stays alive across it. The same rule preserves
application-owned services inherited from ManagedRuntime.

A reused build contributes only the services it wrote, merged into each nested
caller's own Context, so a reused build never overwrites a binding the nested
provide supplied itself. A reused service that depends on another service
keeps the value computed by the enclosing build; use `Layer::fresh` or separate
Layer instances when it must be recomputed.

### Custom Layers

`new Layer( builder )` accepts a builder that receives the input Context and
returns an Effect producing the output Context. Produce it with immutable
`Context.add` and `Context.merge`: an explicit write counts as an output for
sharing even when its value equals an input binding, while unchanged inherited
entries are not outputs.

```boxlang
Mailer = ServiceTag::of( "app/Mailer" );
MailerLive = new Layer( ( baseContext ) => Effect::succeed(
	baseContext.add( Mailer, smtpMailer )
) );
```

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

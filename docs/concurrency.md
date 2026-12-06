# BoxFutures and Fibers

BX Effect runs on BoxLang BoxFutures and named executors. `fromBoxFuture` takes
a factory so construction stays lazy:

```boxlang
request = Effect::fromBoxFuture(
	() => futureNew( () => httpClient.get( url ) )
);
```

Ordinary future rejection is a defect. Use `Effect::tryBoxFuture(try: factory,
catch: mapper)` when an asynchronous operation's errors belong in the expected
failure channel, so `catchTag` and `retry` can handle them. Both constructors
preserve native cancellation as interruption; see the [error model](error-model.md).

`runFuture` yields a native BoxFuture of the success value; `runFutureExit`
yields a BoxFuture of `Exit`. `runFork`, `program.fork()`, `forkIn`, or
`forkDetach` creates a `Fiber`. Fiber methods are plain calls, not Effects:
`await()` blocks and returns the `Exit`, `join()` blocks and returns the value or
throws `bxeffect.EffectFailureException`, `poll()` returns a native `Attempt` of
the `Exit` without waiting, `interrupt()` requests cancellation without waiting
for it, and `isDone()` and `id()` inspect the Fiber. After `interrupt()`,
`await()` can return the interruption before the Fiber's finalizers finish; call
`awaitTermination()` when the next step depends on that cleanup.

The default executor comes from the module's `defaultExecutor` setting, which
defaults to BoxLang's `io-tasks`. Override that setting in your BoxLang
configuration, or construct a runtime with a different existing executor:

```boxlang
runtime = new EffectRuntime( { executor: "cpu-tasks" } );
future = runtime.runFuture( cpuBoundProgram );
```

## Async execution model

`io-tasks` is BoxLang's built-in virtual-thread executor for I/O-bound work. The
runtime interprets each program on it and waits for nested BoxFutures by
blocking that virtual thread. `runFuture` and `runFutureExit` therefore return
immediately, and `runSync` is the explicit caller-blocking boundary.

Use `io-tasks` for programs that wait for child work. A bounded executor can
starve if all its workers wait for children submitted to the same pool. An
explicitly selected CPU executor suits work that does not wait on that pool; it
is not a substitute for the default executor for structured I/O workflows.

`runFuture` completes its BoxFuture exceptionally when the Effect fails, as
`runSync` throws; choose `runFutureExit` when the future should resolve to an
`Exit` for both outcomes (see the [error model](error-model.md)).

Concurrent branches of `all`, `forEach`, and the races, and Fibers started with
`fork`, inherit the caller's Context and are owned by its Scope; `forkIn`
targets an enclosing Scope instead (see
[resources](resources.md#forking-into-an-outer-scope)). `forkDetach` starts a
Fiber that no Scope of the run owns. It inherits the Context but starts with its
own Scope and Layer memo. Under a plain `EffectRuntime`, the application must
keep the Fiber and interrupt it. Under a ManagedRuntime, `close` interrupts and
awaits it before releasing managed services; see
[application-lived background work](managed-runtime.md#application-lived-background-work).

Cancellation is best effort because BoxFuture executors cannot forcibly stop
arbitrary user code. Interrupting a Fiber cancels its runtime task and the
native BoxFuture it is currently awaiting, and the runtime checks for
interruption between instructions, so no later step starts. A cancelled async,
sleep, Semaphore, Queue, PubSub, or collection wait surfaces as the Fiber's
interruption, never as a defect. A closing Scope interrupts its children and
waits for each to finish its finalizers before releasing shared resources, so
user code that ignores interruption delays that boundary until it returns.

### Collections

`Effect::all` and `Effect::forEach` run sequentially unless you pass a
concurrency policy:

```boxlang
Effect::all( programs, { concurrency: 4, mode: "failFast" } );
```

`concurrency` is a positive integer (the default is 1) or `"unbounded"`. Success
values and accumulated Causes follow input order regardless of concurrency.

At concurrency 1, each branch runs to completion in the current interpreter
before the next starts, with no child Fibers; synchronous callbacks run on the
interpreting thread. A failure skips the remaining branches, and interruption
stops before the next branch starts. Above 1, branches run as child Fibers. The
default `"failFast"` mode then requests interruption of unfinished branches
after the first failure, waits for them to terminate, and skips branches not yet
started.

Concurrency is an explicit choice per call. A handler that loads or notifies N
related items through `all` would otherwise open N JDBC connections or HTTP
calls at once, which can exhaust a datasource pool or trip a provider's rate
limit:

```boxlang
// One item at a time: the default.
Effect::all( orders.map( ( order ) => notifyCustomer( order ) ) );

// At most four notifications in flight.
Effect::all( orders.map( ( order ) => notifyCustomer( order ) ), { concurrency: 4 } );

// Every notification at once, only when the provider can take it.
Effect::all( orders.map( ( order ) => notifyCustomer( order ) ), { concurrency: "unbounded" } );
```

This matches BoxLang's own `each`, which is sequential unless `parallel` is set.
The native alternative for unbounded fan-out is `asyncAll`, which runs its
futures on the virtual-thread executor; use `all` with `concurrency` when the
work needs Context, cancellation, cleanup and an ordered result with accumulated
Causes.

Use `mode: "accumulate"` when every branch must be attempted, at any
concurrency. It keeps starting work after failures, waits for all started
branches, and fails with a parallel `Cause` of every failure in input order. One
branch failing does not interrupt its siblings.

`forEach` maps a BoxLang array to Effects with the same policy. The mapper
receives `( value, index )` and runs lazily:

```boxlang
Effect::forEach( users, ( user, index ) => saveUser( user ), {
	concurrency : 4
} );
```

Pass `{ discard: true }` when the work matters but collected values do not; no
result array is built. The input array is finite and eager; use
[Stream](streams.md) for pull-based input.

### Racing and fallbacks

Each constructor rejects an empty array when the value is built, with its own
exception type: `bxeffect.EmptyRaceException`, `bxeffect.EmptyRaceAllException`,
`bxeffect.EmptyRaceFirstException`, and `bxeffect.EmptyFirstSuccessException`.

| Constructor | Runs | Resolves with | When nothing succeeds |
| --- | --- | --- | --- |
| `race` / `raceAll` | Concurrently, as child Fibers | The first success | A parallel Cause of every failure in input order |
| `raceFirst` | Concurrently, as child Fibers | The first completion, success or failure | The first completion's Cause |
| `firstSuccessOf` | Sequentially, in the current interpreter | The first success | The last alternative's Cause |

`race` and `raceAll` are the same operation. A contender that fails or dies
before another succeeds does not win; once one succeeds, the others are
interrupted and awaited, including their finalizers. Hedge a read across a
primary and a replica datasource so that a replica that fails fast does not
decide the request:

```boxlang
rows = Effect::race( [
	queryOrders( "primary", customerId ),
	queryOrders( "replica", customerId )
] );
```

With `raceFirst`, the first branch to complete wins, whether it succeeds or
fails. Race a unit of work against a client-disconnect signal so the disconnect
stops the work and runs its finalizers:

```boxlang
disconnected = Deferred::make();
response = Effect::raceFirst( [
	buildReport( reportId ),
	disconnected.await().flatMap( () => Effect::fail( { _tag: "ClientDisconnected" } ) )
] );
```

`timeout` and `timeoutOption` are first-completion races of the program against
a Clock delay; see [timeouts](schedules.md#timeouts).

`firstSuccessOf` is a sequence of fallbacks, not a race. It runs each
alternative to completion in the current Fiber, with no child Fibers, and stops
at the first success without running later alternatives. Each step is an
`orElse` and follows the typed recovery rule (see
[error model](error-model.md#typed-recovery)): only a Cause that typed recovery
would handle moves on to the next alternative. A defect, an interruption, or a
retained cleanup failure stops the sequence and propagates unchanged. A
read-through lookup tries the primary datasource, then BoxCache, then a paid
HTTP source, and the later sources never run once an earlier one succeeds:

```boxlang
product = Effect::firstSuccessOf( [
	loadProductFromDatabase( productId ),
	loadProductFromCache( productId ),
	fetchProductFromVendor( productId )
] );
```

The native alternative for a first-completion race is `asyncAny`, which returns
the first future to complete but does not interrupt or await the losers or run
their finalizers. BoxFuture has no sequential fallback combinator; an `orElse`
chain gives the same binary fallback that `firstSuccessOf` folds over an array.

Every race and fail-fast `all` waits for interrupted losers to finish their
finalizers before returning. A loser whose cleanup fails has that failure
retained after the primary outcome, marked as cleanup (see
[inspecting a Cause](error-model.md#inspecting-a-cause) and
[resources](resources.md)), so a successful winner can still produce a failure.
Ordinary loser errors and interruption alone never replace a successful winner.
A `firstSuccessOf` alternative whose release fails stops the sequence with that
cleanup failure.

## Deferred

`Deferred` is a single-assignment signal for coordinating Fibers, backed by a
native BoxFuture. Completion methods return lazy Effects and only the first
completion wins.

```boxlang
import models.effect.Deferred@bxeffect;
import models.effect.Effect@bxeffect;

signal = Deferred::make();
waiter = Effect::runFork( signal.await() );

Effect::runSync( signal.succeed( "ready" ) );
value = waiter.join();
```

`succeed`, `fail`, `die`, and `interrupt( fiberId )` complete the signal with
the corresponding `Exit` channel. Use `complete( exit )` when a complete Cause
must be retained. Each completion Effect succeeds with `true` if it won and
`false` if the signal was already complete. `poll()` returns native `Attempt`
containing an `Exit` when the signal is complete.

Interrupting one waiting Fiber does not cancel the shared Deferred or other
waiters; the signal can still be completed.

## cached

`program.cached()` is an in-run memo. It succeeds with an Effect that runs
`program` at most once per run and replays the resulting `Exit` to every caller
in that run: the same value, the same expected failure, the same defect, and a
failure retained from cleanup keeps its cleanup mark. Each execution of
`cached()` creates a new memo, and a separate run that uses it, even one running
at the same time, executes the source afresh. There is no expiry, key, eviction
or cross-run storage: caching across requests belongs to BoxCache `getOrSet`;
see [the BoxCache recipe](native-integrations.md#boxcache).

Several sub-programs and concurrent branches of one request often need the same
tenant-configuration lookup. Wrapping it in `cached()` runs the JDBC query once
for that request, and every branch sees the same value or the same failure:

```boxlang
import models.effect.Effect@bxeffect;

loadTenant = Effect::try(
	try: () => queryExecute(
		"SELECT * FROM tenant_config WHERE tenant_id = :id",
		{ id: tenantId },
		{ datasource: "app" }
	)
);

request = loadTenant.cached().flatMap( tenant =>
	Effect::all( [
		tenant.map( config => config.recordCount ),
		tenant.map( config => listToArray( config.columnList ) )
	], { concurrency: "unbounded" } )
);
```

Concurrent first callers share one in-flight execution. It belongs to the Scope
current when `cached()` ran (in another run, to that run's root Scope), not to
the caller that happened to start it, so interrupting any one caller, including
the first, never cancels it for the others. If the owning Scope closes while the
execution is in flight, that interruption is not memoized: callers still
waiting, and later callers, start a new execution owned by the run's root Scope,
or run the source unshared once the run itself is closing. The execution uses
the Context of the caller that starts it; later callers replay the result
whatever Context they provide.

## Semaphore

`Semaphore` limits how many Fibers run a critical section at once. Waiters
acquire permits in arrival order, and `acquire()` and `release()` are lazy
Effects.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Semaphore@bxeffect;

databaseSlots = Semaphore::make( 8 );

result = Effect::runSync(
	databaseSlots.withPermit( queryEffect )
);
```

Prefer `withPermit()` for application work. It releases exactly one permit only
after a successful acquisition, including when protected work fails, defects,
or the owning Fiber is interrupted. A Fiber interrupted while waiting does not
acquire or release a permit.

## Ref and SynchronizedRef

`Ref` is shared state without hand-written Java interop. Every operation is a
lazy Effect, and `Ref::make( initial )` is itself an Effect, so each execution
allocates an independent cell.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Ref@bxeffect;

progress = Effect::runSync(
	Ref::make( { processed: 0, failed: 0, lastId: 0 } )
);

batchImport = Effect::forEach( ids, ( id ) => {
	return loadRecord( id )
		.flatMap( () => progress.update( ( record ) => {
			return { processed: record.processed + 1, failed: record.failed, lastId: id };
		} ) )
		.catchAll( () => progress.update( ( record ) => {
			return { processed: record.processed, failed: record.failed + 1, lastId: id };
		} ) );
}, { concurrency: 8 } );

Effect::runSync( batchImport );
status = Effect::runSync( progress.get() );
```

A status endpoint can call `progress.get()` at any time, and no concurrent
update is lost. `get`, `set`, `getAndSet`, `update`, `getAndUpdate` and
`updateAndGet` behave as named; `modify` takes a function returning
`[ result, next ]` and yields `result`. Updates are atomic compare-and-set
loops, so an update function may run more than once and must be pure. Treat
stored values as immutable and replace them instead of mutating them in place.
A throwing update function is a defect and leaves the value unchanged.

`SynchronizedRef` adds `updateEffect`, `modifyEffect`, `getAndUpdateEffect` and
`updateAndGetEffect`, whose functions return an Effect. Every write, including
plain `set` and `update`, takes a single shared permit, so writes are serialised
and each update and its inner Effect run exactly once; `get` never waits.
Waiting for the permit is interruptible. A failed, defective, or interrupted
update leaves the value unchanged and releases the permit. The next value is
stored only once the update's outcome is fixed, in the same uninterruptible step
that returns the permit: an interruption observed during the update discards
the write, and an interruption requested after the write is observed by
whatever runs next.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.SynchronizedRef@bxeffect;

token = Effect::runSync( SynchronizedRef::make( "" ) );

currentToken = token.modifyEffect( ( cached ) => {
	if ( len( cached ) ) {
		return Effect::succeed( [ cached, cached ] );
	}
	return refreshTokenEffect.map( ( fresh ) => [ fresh, fresh ] );
} );
```

Concurrent callers of `currentToken` wait for the permit, and only the first one
performs the refresh. A caller interrupted while waiting never runs its update.

Native alternatives exist. Raw JDK atomics through interop and the `lock`
component work, but they block, sit outside Effect composition, are not
interruptible while waiting, and make a program non-lazy. BoxCache suits shared
values with expiry or eviction. State that lives for the whole application
belongs in the `application` scope or in a ManagedRuntime Layer; a Ref is for
state shared by Fibers within one program or service.

## FiberSet

`FiberSet` manages a group of workers that arrive over time as one unit. A
webhook dispatcher, for example, starts one Fiber per delivery as deliveries
arrive, tracks them together, and drains or clears them on shutdown.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Deferred@bxeffect;
import models.effect.FiberSet@bxeffect;

ready = Deferred::make();
stopping = Deferred::make();

// The dispatcher run's Scope owns the set and every delivery Fiber.
dispatcher = Effect::runFork(
	FiberSet::make()
		.tap( ( deliveries ) => ready.succeed( deliveries ) )
		.flatMap( ( deliveries ) => stopping.await().flatMap( ( drain ) => {
			return drain ? deliveries.awaitEmpty() : deliveries.clear();
		} ) )
);
deliveries = Effect::runSync( ready.await() );

// Each incoming delivery starts one member while the dispatcher is running.
Effect::runSync( deliveries.run( sendWebhook( delivery ) ) );

// On shutdown, drain in-flight deliveries (or pass false to cancel them).
Effect::runSync( stopping.succeed( true ) );
dispatcher.await();
```

`FiberSet::make()` is an Effect that creates a set owned by the current Scope:
the innermost `Effect::scoped` region or the run's root. Members are ordinary
children of that Scope, admitted the same way as
[`forkIn`](resources.md#forking-into-an-outer-scope).

- `run( effect )` forks a member with the Context at the call site and returns
  its Fiber. The member removes itself from the set when it terminates, and its
  Fiber completes only after that, so `size()` never still counts a member
  whose `await()` has returned. Interrupting the Fiber that calls `run` never
  leaves an untracked member.
- `join()` is fail-fast. As soon as any member ends with an expected failure or
  a defect, it fails with that member's complete Cause, without waiting for or
  interrupting the other members; with no failure it succeeds once the set is
  empty. The first failure is kept, so later joins report it too, until
  `clear()` runs. Members that were only interrupted are not failures. The first
  join claims the failed member's cleanup failure, so the owning Scope does not
  report it a second time.
- `awaitEmpty()` waits until no members remain, whatever their outcomes.
- `clear()` forgets the stored first failure, interrupts the current members
  and waits for each to finish its finalizers. Members it stops never become
  join failures; a cleanup failure of one stays with the owning Scope, which
  reports it once. The set keeps admitting new members afterwards.
- `size()` returns the number of live members.

`make` and every set operation are lazy Effects. Waiting in `join`,
`awaitEmpty`, and `clear` is interruptible, and interrupting one waiter does not
affect the set or other waiters.

Closing the owning Scope stops admission, interrupts and awaits every member,
and only then runs that Scope's finalizers, so members can still use resources
the Scope acquired. After the Scope stops admitting, `run` returns an
already-interrupted Fiber that never runs its program and is not tracked. A
set made inside a short run, such as a `runSync` that only returns the set, is
therefore already closed; keep the owning run or region alive for as long as
members should start, as the dispatcher above does.

Use FiberSet for dynamic membership with individual cancellation: workers are
added one at a time as events arrive, and each member's Fiber can still be
interrupted on its own. BoxLang executors track tasks, but not Effect Fibers,
Scope ordering, or interruption, and `Effect::forEach` and `Effect::all` with
`concurrency` need all their input up front.

A fixed-size pool fed from a queue does not need FiberSet. Use concurrent
[`Stream.mapEffect`](streams.md#bounded-concurrent-mapping) over
[`Stream::fromQueue`](streams.md#queue-and-pubsub-bridges) instead. It bounds
the running workers, applies backpressure to producers, and ends when the Queue
shuts down:

```boxlang
import models.effect.Queue@bxeffect;
import models.effect.Stream@bxeffect;

deliveryQueue = Queue::bounded( 256 );

pool = Stream::fromQueue( deliveryQueue )
	.mapEffect( ( delivery ) => sendWebhook( delivery ), { concurrency: 8 } )
	.runDrain();
```

## Queue

`Queue` provides an Effect-aware FIFO buffer with explicit shutdown. Use
`Queue::bounded( capacity )` for backpressure or `Queue::unbounded()` when no
producer limit is required.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Queue@bxeffect;

requests = Queue::bounded( 64 );
Effect::runSync( requests.offer( request ) );
nextRequest = Effect::runSync( requests.take() );
```

`offer()` and `take()` are lazy. A bounded `offer()` waits until a consumer
makes room, and an empty `take()` waits for a producer. `poll()` is the
non-blocking inspection operation: it returns native `Attempt` and, if it
removes an item, wakes one blocked producer.

Messages must be non-null so a present poll result always identifies a message.
`offer(null)` constructs lazily but fails with a
`bxeffect.InvalidQueueValueException` defect when run, without inserting a
message or waiting for capacity, even on a shut-down Queue.

`shutdown()` is lazy and idempotent: the first execution returns `true`; later
executions return `false`. It wakes blocked producers and consumers. Existing
buffered items can still be taken after shutdown; once drained, `take()` and
all post-shutdown `offer()` operations fail in the expected-error channel with:

```boxlang
{
	_tag : "QueueShutdown",
	operation : "offer", // or "take"
	message : "Queue is shut down"
}
```

Interrupting a Fiber blocked in `offer()` or `take()` produces an interruption
Cause. A cancelled producer does not insert its value, and a cancelled consumer
does not remove a value that arrives afterwards.

A Queue is not Scope-owned and is never closed automatically. The application
that creates it owns its lifetime and should execute `shutdown()` when its
producers and consumers must stop. For broadcast to several consumers, use
PubSub. To consume a Queue as a Stream, use
[`Stream::fromQueue`](streams.md#queue-and-pubsub-bridges).

## PubSub

`PubSub` broadcasts each accepted value to every subscription that is active at
publication. Unlike Queue consumers, subscribers do not compete for a shared
item. Use `PubSub::bounded( capacity )` to make a publisher wait for the
slowest active subscriber, or `PubSub::unbounded()` when that limit is not
needed.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.PubSub@bxeffect;

events = PubSub::bounded( 64 );
subscription = Effect::runSync( events.subscribe() );

Effect::runSync( events.publish( { type: "Created" } ) );
event = Effect::runSync( subscription.take() );
Effect::runSync( subscription.unsubscribe() );
```

`subscribe()`, `publish()`, and `take()` are lazy Effects. Messages are
delivered only to subscriptions active when `publish()` runs; no replay buffer
is retained for a later subscriber. In a bounded hub, a publish waits when any
active subscription has reached capacity. Taking from, or unsubscribing, that
slow subscriber makes room for blocked publishers.

Messages must be non-null. `publish(null)` fails lazily with a
`bxeffect.InvalidPubSubValueException` defect without delivery or capacity
consumption, including with no subscribers or after shutdown. This keeps
subscription `poll(): Attempt<value>` unambiguous.

Subscriptions are explicit application-owned resources. Prefer
`withSubscription( use )` when the consumer has one Effect lifetime:

```boxlang
value = Effect::runSync(
	events.withSubscription( subscription =>
		events.publish( "ready" ).flatMap( () => subscription.take() )
	)
);
```

It unsubscribes after `use` succeeds, fails, defects, or is interrupted.
Explicit subscriptions must eventually run `unsubscribe()`; subscribing does not
implicitly attach to a runtime Scope.

`shutdown()` is lazy and idempotent. It drops pending subscription values,
wakes all blocked operations, and makes later `publish`, `subscribe`, and
`take` calls fail through the expected-error channel:

```boxlang
{ _tag : "PubSubShutdown", operation : "publish", message : "PubSub is shut down" }
{ _tag : "SubscriptionShutdown", operation : "take", message : "PubSub subscription is shut down" }
```

The first form represents the closed hub; the second represents an explicitly
unsubscribed subscription. Interruption of a blocked publish or take remains a
Fiber interruption Cause and does not deliver or consume a later value.

PubSub has no replay, dropping, sliding, or batch strategies. To consume a
PubSub as a Stream, use
[`Stream::fromPubSub`](streams.md#queue-and-pubsub-bridges).

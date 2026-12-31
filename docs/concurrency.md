# BoxFutures and Fibers

Use `Effect::runFuture( program )` when a caller expects a native BoxFuture.
It returns without waiting and completes exceptionally on failure.
`runFutureExit` resolves with an Exit instead. To call a native async API
inside a program, defer creating the future until execution.

```boxlang
request = Effect::tryBoxFuture(
	try: () => http( url ).get().timeout( 10 ).sendAsync(),
	catch: error => { _tag: "TransportError", message: error.message }
);
```

Each retry creates a new future. Use `fromBoxFuture(factory)` when rejection
should be a defect. Both constructors preserve cancellation as interruption.
See the [HTTP recipe](native-integrations.md#http) for status handling.

## Work with a Fiber

`program.fork()` describes starting a child in the current Scope. Compose its
handle with other steps. This report starts the orders query, loads a profile
and then waits for the orders. A failed join preserves the child's Cause.

```boxlang
report = loadOrders( customerId ).fork().flatMap( worker =>
	loadProfile( customerId ).flatMap( profile =>
		worker.join().map( orders => { profile: profile, orders: orders } )
	)
);
```

| Inside a program | At a blocking boundary |
| --- | --- |
| `worker.join()` propagates the child's value or full Cause. | `joinSync()` returns the value or throws `bxeffect.EffectFailureException`. |
| `worker.await()` succeeds with the terminal Exit for inspection. | `awaitSync()` returns the terminal Exit. |
| `worker.interrupt()` requests interruption and yields the terminal Exit after cleanup. | `interruptSync()` requests interruption and blocks through cleanup for the Exit. |

The first column returns **lazy Effects**. A standalone `worker.interrupt()`
starts nothing. All six operations wait through finalization. Cancelling a
waiter leaves the child and other waiters alone. If `interrupt()` already
sent a request, the child's cleanup continues.

At a boundary, `Effect::runFork( program )` starts a Fiber immediately.
`id()` and `isDone()` inspect it. `poll()` returns a native Attempt of an Exit.
`requestInterrupt()` signals cancellation without waiting. During cleanup
`isDone()` may already be true and `poll()` may report interruption. Once
the Fiber terminates, `poll()` returns its actual Exit, including any cleanup
failures. A late request cannot change a completed success. Use `awaitSync()`
for that final outcome or `awaitTermination()` to wait and keep the handle.

## Async execution model

BoxLang owns the executors. The module's `defaultExecutor` setting defaults to
`io-tasks`, the virtual-thread executor. A bounded pool can starve if all its
workers wait for children submitted to the same pool. For independent CPU work
you can select a configured executor.

```boxlang
import models.effect.EffectRuntime@bxeffect;

runtime = new EffectRuntime( { executor: "cpu-tasks" } );
future = runtime.runFuture( cpuBoundProgram );
```

Interruption reaches the outer task and the active nested BoxFuture. The
runtime checks for cancellation between instructions. Blocking native code
may keep running. Set native deadlines and allow time for finalizers.

A Scope stops and awaits its ordinary children before releasing resources.
Use [forkIn](resources.md#forking-into-an-outer-scope) to target an enclosing
Scope and [ManagedRuntime.runFork](managed-runtime.md#application-lived-background-work)
for an application worker. Resolve services from the worker's owner.

### Collections

For a known set of independent requests, `all` accepts an array or a named
struct of Effects. It preserves shape, keys and the order observed when you
build the program. Completion order never rearranges successful results.

```boxlang
dashboard = Effect::all( {
	profile: loadProfile( customerId ),
	orders: loadOrders( customerId )
}, { concurrency: 2 } );

summary = dashboard.map( data => data.profile.name & ": " & data.orders.len() );
```

Use `forEach` when each input needs the same operation. Its mapper receives
the value and a one-based index when the program runs. The
[README import](../README.md) keeps malformed rows in their original positions.

```boxlang
deliveries = Effect::forEach(
	orders,
	( order, index ) => notifyCustomer( order ),
	{ concurrency: 4, mode: "result" }
);
```

Both calls default to `concurrency: 1`. Items run sequentially without child
Fibers. Choose a larger positive integer to cap active branches, or
`"unbounded"` when every item can run at once. Size the limit for the native
connection pool or service quota. Choose the failure policy independently.

| Mode | Behavior |
| --- | --- |
| `"failFast"` (default) | Stop starting work at the first failure. Interrupt and await unfinished siblings. |
| `"accumulate"` | Keep running the remaining items. Combine failures into one Cause in input order. |
| `"result"` | Return one Result per item for successes and purely expected failures. |

For a purely expected failure with multiple leaves, the item Result holds
its first failure. Result mode is stricter than [typed recovery](error-model.md#typed-recovery).
If a Cause contains even one interruption, defect or retained cleanup failure,
the complete Cause stays at collection level, including any expected errors.
Use `{ discard: true }` with `forEach` when only the work matters. For a
large or live input use a [Stream](streams.md).

### Racing and fallbacks

| Goal | Two contenders | Nonempty array |
| --- | --- | --- |
| First success | `race(a, b)` | `raceAll(programs)` |
| First completion, including a failure | `raceFirst(a, b)` | `raceAllFirst(programs)` |
| Sequential fallback after an expected failure | `a.orElse(b)` | `firstSuccessOf(programs)` |

A read can try a primary and replica concurrently. A fast failure from one
still gives the other a chance. If neither succeeds, the parallel Cause
contains failures in input order.

```boxlang
rows = Effect::race(
	queryOrders( "primary", customerId ),
	queryOrders( "replica", customerId )
);
```

Use first completion when a disconnect signal should stop a report even
though the signal produces an expected failure.

```boxlang
disconnected = Deferred::make();
response = Effect::raceFirst(
	buildReport( reportId ),
	disconnected.await().andThen( Effect::fail( { _tag: "ClientDisconnected" } ) )
);
```

Concurrent races interrupt and await losing Fibers. Ordinary loser errors
do not replace a success, but a failed release can turn a winning success
into failure. See [cleanup marks](error-model.md#inspecting-a-cause).

`firstSuccessOf` runs alternatives one at a time under the
[typed recovery rule](error-model.md#typed-recovery). It stops on success,
a defect, interruption alone or a retained cleanup failure. If it exhausts
the alternatives, it propagates the last Cause.

```boxlang
product = Effect::firstSuccessOf( [
	loadProductFromDatabase( productId ),
	loadProductFromCache( productId ),
	fetchProductFromVendor( productId )
] );
```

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
value = waiter.joinSync();
```

`succeed`, `fail`, `die`, and `interrupt( fiberId )` complete the signal with
the corresponding `Exit` channel. Use `complete( exit )` when a complete Cause
must be retained. Each completion Effect succeeds with `true` if it won and
`false` if the signal was already complete. `poll()` returns native `Attempt`
containing an `Exit` when the signal is complete.

Interrupting one waiting Fiber does not cancel the shared Deferred or other
waiters; the signal can still be completed.

## cached

`program.cached()` returns an Effect that creates a shared computation.
Use that computation several times in one run to replay the complete Exit,
including expected errors, defects and cleanup marks. Executing `cached()`
again creates a separate computation. Another run starts its own execution.
For keys, expiry or sharing across runs use [BoxCache](native-integrations.md#boxcache).

Concurrent branches of one request often need the same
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

Concurrent first callers share one in-flight execution. Cancelling one caller
leaves it running for the others. A defect is replayed like any other Exit.
If its owning Scope interrupts it, that attempt can be retried. Ownership
starts with the Scope where `cached()` ran and falls back to the root Scope
in another run or after that Scope stops admitting work. Within the same
Scope the first caller's Context is visible. When the caller is inside a
shorter lifetime, the shared execution uses the owner's bindings. A missing
dependency there is a defect. Avoid capturing shorter-lived handles.

Every reader gets the complete Exit, including any cleanup failures. If all
readers leave before receiving it, the owning Scope reports the unobserved
cleanup once when it closes. A reader in an enclosing Scope may still be
waiting at that point. If it also leaves without receiving the Exit, the
run reports the cleanup when it ends.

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

Use BoxCache for keyed values with expiry or eviction.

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
dispatcher.joinSync();
```

`FiberSet::make()` is an Effect that creates a set owned by the current Scope:
a local region, a Layer provision or the root of a run. Members are ordinary
children of that Scope, admitted the same way as
[`forkIn`](resources.md#forking-into-an-outer-scope).

- `run( effect )` forks a member under the set's owner and returns its
  Fiber. A member uses the bindings of the set's owner, so provide any service
  it needs where the set is made.
  Each member leaves the set before its Fiber reports completion. Interrupting
  the caller of `run` never leaves an untracked member.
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

# BoxFutures and Fibers

BX Effect reuses BoxLang BoxFutures and named executors. `fromBoxFuture` takes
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
yields a BoxFuture of `Exit`. `runFork`, `program.fork()`, `forkIn`, or `forkDetach` creates a logical
`Fiber` with `await`, `join`, `poll`, `interrupt`, `isDone`, and `id`.

The default executor is read lazily from the activated module's
`defaultExecutor` setting (which defaults to BoxLang's `io-tasks`). Applications
can override that module setting in their BoxLang configuration or construct a
runtime explicitly with a different existing BoxLang executor:

```boxlang
runtime = new EffectRuntime( { executor: "cpu-tasks" } );
future = runtime.runFuture( cpuBoundProgram );
```

## Async execution model

`io-tasks` is BoxLang's built-in virtual-thread executor for unlimited
I/O-bound work. BX Effect deliberately runs its iterative interpreter there and
awaits nested BoxFutures with `get()`. This keeps scheduling, executor
ownership, and future behavior entirely in BoxLang rather than introducing a
second scheduler or a custom continuation framework.

Consequently, `runFuture` and `runFutureExit` return immediately, while their
interpreter task may wait in a virtual thread. `runSync` is the explicit
caller-blocking boundary. The concurrency benchmark exercises up to 256
concurrently delayed branches; retain its checks when changing executor or
async-boundary behavior.

Use `io-tasks` for programs that wait for child work. A bounded executor can
starve if all its workers wait for children submitted to the same pool.
An explicitly selected CPU executor suits work that does not wait on that pool;
it is not a substitute for the default executor for structured I/O workflows.

`runFuture` mirrors `runSync`: an Effect failure completes the native BoxFuture
exceptionally. `get()` exposes BoxLang's normal execution wrapper around the
underlying `bxeffect.EffectFailureException`; choose `runFutureExit` when the future
should resolve to an `Exit` for both outcomes.

Sequential `forEach` and `all` (the default, or `concurrency: 1`) advance each item in
the current iterative interpreter. It creates each mapper's Effect on demand,
preserves Context restoration and finalizers, and checks Fiber cancellation
before starting another item. It does not create a child Fiber per item;
synchronous user callbacks execute on the thread interpreting the collection.
Use concurrent options when separate child Fibers are needed. `all` shares
this path at concurrency 1 and creates no child Fibers; `concurrency: "unbounded"`
or an integer above 1 opts into them. Input order determines results and
accumulated Causes regardless of concurrency.

Use `Effect::all` with a `concurrency` option, `race`, `raceAll`, or `raceFirst`
for concurrent programs. Branches
inherit the caller's Context and are owned by its Scope; `forkIn` targets an
enclosing Scope instead (see [resources](resources.md#forking-into-an-outer-scope)).
`forkDetach` starts a Fiber that no Scope of the run owns. It inherits the
Context but starts with its own Scope and Layer memo. Under a plain
`EffectRuntime`, the application must keep the Fiber and interrupt it. Under a
ManagedRuntime, the Fiber joins the runtime's active runs and `close` interrupts
and awaits it before releasing managed services; see
[application-lived background work](managed-runtime.md#application-lived-background-work).
Cancellation is
best-effort because BoxFuture executors cannot forcibly stop arbitrary user
code. An interrupted Fiber requests cancellation of both its outer runtime
future and the native BoxFuture currently awaited by the interpreter. Scope
finalizers still follow their normal lifecycle path.

The interpreter also observes a cancellation request between instructions, so
work after the canceled instruction does not resume merely because no native
wait was active at that instant. Parent Scope shutdown stops child admission,
requests interruption for every admitted child, and waits for each child's
internal termination before releasing shared scoped resources. Arbitrary user
code that cannot be interrupted may therefore delay the parent boundary until
it returns; this is the resource-safe consequence of best-effort cancellation.

If cancellation causes an async, sleep, semaphore, Queue, or concurrent
collection wait to throw, the runtime normalizes that boundary to the Fiber's
interruption Cause. It never exposes a native canceled-wait wrapper as a
defect.

`Effect::all` accepts an optional policy struct:

```boxlang
Effect::all( programs, { concurrency: 4, mode: "failFast" } );
```

`concurrency` is a positive integer (the default is 1) or `"unbounded"`. `all`
preserves success-value order. At concurrency 1 it runs each branch to
completion, with no overlap and no child Fibers, before starting the next; a
failure skips the remaining branches, and interruption stops before the next
branch starts. At higher concurrency its default `"failFast"` mode requests
interruption for unfinished started branches after the first failure, waits for
their interpreters to terminate, and skips branches not yet started.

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

Use `mode: "accumulate"` when every branch must be attempted, including at
concurrency 1. It continues starting bounded work after failures, waits for all started branches, and
returns every failure in a deterministic parallel `Cause` in input order.
Accumulation does not request sibling interruption merely because one branch
fails.

Fail-fast `all` and every race request interruption of running losers and wait
for their interpreters to terminate before returning. A losing branch's Scope
still runs its finalizers exactly once; interruption remains best effort for
arbitrary user code.

### Racing and fallbacks

The racing family follows Effect 4. Each constructor rejects an empty array
when the value is built, with its own exception type:
`bxeffect.EmptyRaceException`, `bxeffect.EmptyRaceAllException`,
`bxeffect.EmptyRaceFirstException`, and `bxeffect.EmptyFirstSuccessException`.

| Constructor | Runs | Resolves with | When nothing succeeds |
| --- | --- | --- | --- |
| `race` / `raceAll` | Concurrently, as child Fibers | The first success | A parallel Cause of every failure in input order |
| `raceFirst` | Concurrently, as child Fibers | The first completion, success or failure | The first completion's Cause |
| `firstSuccessOf` | Sequentially, in the current interpreter | The first success | The last alternative's Cause |

`race` and `raceAll` are the same operation under both Effect 4 names. A
contender that fails or dies before another succeeds does not win; once one
succeeds, the others are interrupted and awaited, including their finalizers.
Hedge a read across a primary and a replica datasource so that a replica that
fails fast does not decide the request:

```boxlang
rows = Effect::race( [
	queryOrders( "primary", customerId ),
	queryOrders( "replica", customerId )
] );
```

`raceFirst` is the earlier `race`: the first branch to complete wins, whether it
succeeds or fails. Race a unit of work against a client-disconnect signal so the
disconnect stops the work and runs its finalizers:

```boxlang
disconnected = Deferred::make();
response = Effect::raceFirst( [
	buildReport( reportId ),
	disconnected.await().flatMap( () => Effect::fail( { _tag: "ClientDisconnected" } ) )
] );
```

`timeout` and `timeoutOption` are first-completion races of the program against
a Clock delay.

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

Use `forEach` to map a BoxLang array to Effects. The mapper is lazy, output
order follows input order, and it runs sequentially by default. Supply the same
`concurrency` policy to opt into parallel work:

```boxlang
Effect::forEach( users, ( user, index ) => saveUser( user ), {
	concurrency : 4
} );
```

Pass `{ discard: true }` when the work matters but collected values do not.
The interpreter drops successful branch outputs instead of building a result
array. Input descriptions are still finite and eager; use Stream for pull-based
input. Prefer a bounded concurrency limit to control active child work. Larger
collections consume notifications without repeatedly scanning the active set.

Failed loser cleanup is retained by `race`, `raceAll`, `raceFirst`, and
fail-fast `all`, in sequence after the primary outcome, and its leaves report
`isCleanup()` (see [error model](error-model.md#inspecting-a-cause)). A successful winner can therefore
produce a failure when a loser cannot release its resources. Ordinary loser
errors and interruption alone do not replace a successful winner. Typed recovery
does not discard the retained failure. A `firstSuccessOf` alternative whose
release fails stops the sequence with that cleanup failure. Root shutdown
also retains cleanup failures from unjoined children; see [resources](resources.md).

## Deferred

`Deferred` is a single-assignment signal for coordinating Fibers. It wraps a
native BoxFuture; it is not another promise implementation. Completion methods
return lazy Effects and only the first completion wins.

```boxlang
import models.effect.Deferred@bxeffect;
import models.effect.Effect@bxeffect;

signal = Deferred::make();
waiter = Effect::runFork( signal.await() );

Effect::runSync( signal.succeed( "ready" ) );
value = waiter.join();
```

`succeed`, `fail`, `die`, and `interrupt` complete the signal with the
corresponding `Exit` channel. Use `complete( exit )` when a complete Cause must
be retained. `poll()` returns native `Attempt` containing an `Exit` when the
signal is complete.

Each `await()` creates a dependent native future for that waiter. Interrupting
one waiting Fiber therefore does not cancel the shared Deferred or other
waiters; the original signal can still be completed.

## cached

`program.cached()` is an in-run memo. It succeeds with an Effect that runs
`program` at most once per run and replays the resulting `Exit` to every caller
in that run: the same value, the same expected failure, the same defect, and a
failure retained from cleanup keeps its cleanup mark. It complements BoxCache
and does not replace it: there is no expiry, key, eviction or cross-run
storage, and each execution of `cached()` creates a new memo. A separate run
that uses the memo, even one running at the same time, executes the source
afresh, once, and shares nothing with other runs.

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

Concurrent first callers share one in-flight run, as the Layer memo does for
service builds. The execution is a child of the Scope current when `cached()`
ran (in another run, of that run's root Scope), not of the caller that happened
to start it, so interrupting any one caller, including the first, never cancels
it for the others. Each waiter reads the shared outcome through its own
dependent future, as `Deferred.await()` does. When the owning Scope closes it
interrupts and awaits an in-flight execution first. That interruption is not
memoized: callers still waiting, and later callers, start a new execution owned
by the run's root Scope, or run the source unshared once the run itself is
closing. The execution uses the Context of the caller that starts it; later
callers replay the result whatever Context they provide.

Real caching, such as expiry or sharing across requests, belongs to BoxCache
`getOrSet`; see [the BoxCache recipe](native-integrations.md#boxcache). Use
`cached()` for a value that is expensive to compute but only needs to be
computed once while a single run is working.

## Semaphore

`Semaphore` coordinates a bounded number of concurrent critical sections. It
uses a fair `java.util.concurrent.Semaphore` internally, while `acquire()` and
`release()` remain lazy Effects.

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
acquire or release a permit. As with all runtime waits, Fiber interruption is
best effort and relies on the configured BoxLang executor to interrupt the
waiting runtime thread.

## Ref and SynchronizedRef

`Ref` is shared state without hand-written Java interop. It stores its value in
a private `java.util.concurrent.atomic.AtomicReference`, and every operation is
a lazy Effect. `Ref::make( initial )`
is itself an Effect, so each execution allocates an independent cell.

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
`[ result, next ]` and yields `result`. Updates are atomic compare-and-set loops
on the native reference, so an update function may run more than once and must
be pure. Treat stored values as immutable and replace them instead of mutating
them in place. A throwing update function is a defect and leaves the value
unchanged.

`SynchronizedRef` adds `updateEffect`, `modifyEffect`, `getAndUpdateEffect` and
`updateAndGetEffect`, whose functions return an Effect. It reuses the
`Semaphore` instruction: writes take one permit, so they are serialised, and
the Effect inside runs exactly once. Waiting for the permit is interruptible.
A failed, defective, or interrupted update leaves the value unchanged and
releases the permit. The next value is stored in the same uninterruptible step
that returns the permit, once the update's outcome is fixed: an interruption
observed during the update discards the write, and no further step of the
update follows a stored write. As with any completed step, an interruption
requested after that is observed by whatever runs next. Plain writes such as
`set` and `update` take the same permit and run their function once, and `get`
never waits.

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
[`forkIn`](resources.md#forking-into-an-outer-scope), so there is no second
ownership model.

- `run( effect )` forks a member with the Context at the call site and returns
  its Fiber. The member removes itself from the set when it terminates, and its
  Fiber completes only after that, so `size()` never still counts a member
  whose `await()` has returned.
  Registration happens while the Scope admits the child, so interrupting the
  Fiber that calls `run` never leaves an untracked member.
- `join()` is fail-fast, as in Effect 4. As soon as any member ends with an
  expected failure or a defect, it fails with that member's complete Cause,
  without waiting for or interrupting the other members; with no failure it
  succeeds once the set is empty. The first failure is kept, so later joins
  report it too, until `clear()` runs. Members that were only interrupted are
  not failures. The first join claims the failed member's cleanup failure, so
  the owning Scope does not report it a second time.
- `awaitEmpty()` waits until no members remain, whatever their outcomes.
- `clear()` forgets the stored first failure, interrupts the current members
  and waits for each to finish its finalizers. Members it stops never become
  join failures; a cleanup failure of one stays with the owning Scope, which
  reports it once. The set keeps admitting new members afterwards.
- `size()` returns the number of live members.

`make` and every set operation are lazy Effects. Waiting in `join`,
`awaitEmpty`, and `clear` is interruptible, and
interrupting one waiter does not affect the set or other waiters.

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
producer limit is required. It uses a JDK `ReentrantLock` and conditions to
coordinate mutable queue state; its blocking operations are interpreter
instructions, not nested worker futures.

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
`offer(null)` constructs lazily but fails with an `InvalidQueueValueException`
defect when run, without inserting a message or waiting for capacity. Argument
validation precedes shutdown handling; even a closed queue rejects null this way.

`shutdown()` is lazy and idempotent: the first execution returns `true`; later
executions return `false`. It wakes blocked producers and consumers. Existing
buffered items can still be taken after shutdown; once drained, `take()` and
all post-shutdown `offer()` operations fail in the expected-error channel with:

```boxlang
{
	_tag : "QueueShutdown",
	operation : "offer" // or "take"
}
```

Fiber interruption of a blocked `offer()` or `take()` produces an interruption
Cause. The runtime observes its cancellation state before mutating the queue,
so a canceled producer does not insert a value and a canceled consumer does not
remove a subsequently available value. As with every Fiber operation,
interruption remains best effort if arbitrary user code itself is running.

Queue state is deliberately not Scope-owned and is never closed automatically.
The application that creates a Queue owns its lifetime and should execute
`shutdown()` when its producers and consumers must stop. Queue does not imply a
subscription or broadcast. To consume a Queue as a Stream, use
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

Messages must be non-null. `publish(null)` fails lazily with an
`InvalidPubSubValueException` defect without delivery or capacity consumption,
including with no subscribers or after shutdown. This keeps subscription
`poll(): Attempt<value>` unambiguous.

Subscriptions are explicit application-owned resources. Prefer
`withSubscription( use )` when the consumer has one Effect lifetime:

```boxlang
value = Effect::runSync(
	events.withSubscription( subscription =>
		events.publish( "ready" ).flatMap( () => subscription.take() )
	)
);
```

It releases the subscription with `ensuring` after `use` succeeds, fails,
defects, or is interrupted. Explicit subscriptions must eventually run
`unsubscribe()`; subscribing does not implicitly attach to a runtime Scope.

`shutdown()` is lazy and idempotent. It drops pending subscription values,
wakes all blocked operations, and makes later `publish`, `subscribe`, and
`take` calls fail through the expected-error channel:

```boxlang
{ _tag : "PubSubShutdown", operation : "publish" }
{ _tag : "SubscriptionShutdown", operation : "take" }
```

The first form represents the closed hub; the second represents an explicitly
unsubscribed subscription. Interruption of a blocked publish or take remains a
Fiber interruption Cause and does not deliver or consume a later value.

This intentionally omits Effect v4's replay, dropping, sliding, batch, and
implicit Scope-owned subscription strategies. Those need separate semantics and
tests before BX Effect broadens the API. To consume a PubSub as a Stream, use
[`Stream::fromPubSub`](streams.md#queue-and-pubsub-bridges).

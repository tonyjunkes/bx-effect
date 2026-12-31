# Pull-based Streams

A BX Effect `Stream` describes zero or more effectful values. It is lazy and
reusable: every consumer opens a fresh cursor, requests one batch at a time,
and closes the source after success, failure, defect, or interruption.

```boxlang
import models.effect.Effect@bxeffect;
import models.effect.Stream@bxeffect;

program = Stream::fromArray( users )
	.filter( user => user.active )
	.mapEffect( user => saveUser( user ) )
	.take( 100 )
	.runCollect();

saved = Effect::runSync( program );
```

Streams use native arrays as pull batches and native `Attempt` for
end-of-stream. An empty Attempt means normal completion; expected errors,
defects, and interruption remain in the Effect Cause.

Sequential operators request only the values they need.
`fromArray(users).mapEffect(fetchProfile).take(1)` maps only the first value;
`filter` examines only enough inputs to find the next match. `takeWhile` must
inspect its first rejected value, then stops. `grouped(10).take(1)` requests
only the first ten inputs, and `flatMap` opens one inner Stream at a time.
An effectful consumer failure stops further upstream transformations.
`fromArray` snapshots the array structure when it is constructed, and each run
has its own position. Full collection and folding may process arrays in batches;
the batch size is private and not an application contract.

## Stateful and resource-backed sources

`unfoldEffect` produces one value at a time. Its step returns an Effect of empty
Attempt to finish or present `{ value, state }` to continue:

```boxlang
pages = Stream::unfoldEffect( 1, page =>
	page > 5
		? Effect::succeed( attempt() )
		: fetchPage( page ).map( response => attempt( {
			value : response,
			state : page + 1
		} ) )
);
```

Use `Stream::acquireRelease(acquire, release, use)` when the source owns a file
handle, cursor, or other resource. Acquisition starts only when a consumer runs.
Completion, early `take`, consumer failure, and Fiber interruption, including
interruption while the cursor is still opening, release exactly once, before
following work or outer recovery runs. A release failure remains in the
consumer's Cause.

## Provide services for one consumption

Put `provide` after the operators that need the service. Each consumption
keeps one Layer lifetime from open through every pull and source cleanup,
including an early stop. Two consumers get separate local builds. A service
inherited from an enclosing owner stays with that owner.

```boxlang
enriched = Stream::fromArray( ids )
	.mapEffect( id => Effect::service( Catalog ).flatMap( client =>
		Effect::sync( () => client.find( id ) )
	) )
	.provide( catalogLive );

report = enriched.runForEach( item => writeItem( item ) );
```

Here `writeItem` runs outside the supplied Stream's bindings. If the consumer
also needs the client, put the Layer around the entire consumer Effect,
for example `rows.runForEach( writeItem ).provide( catalogLive )`. A supplied
Context changes visibility only.

## Transforming and consuming

`map`, `filter`, `takeWhile`, `scan`, and `runFold` take synchronous callbacks;
exceptions are defects. `mapEffect`, `tap`, and `runForEach` take callbacks that
return Effects and run sequentially by default. `concat` and `flatMap` are also
sequential. Explicit concurrent mapping and merging are described below.

## Bounded concurrent mapping

Use `mapEffect(mapper, { concurrency: N })` for independent asynchronous work.
The default remains sequential; `N` must be a positive whole number. For example,
given an application `loadProfile(id)` that returns an Effect:

```boxlang
profiles = Stream::fromArray( userIds )
	.mapEffect( id => loadProfile( id ), { concurrency: 8 } )
	.runForEach( profile => saveProfile( profile ) );

Effect::runSync( profiles );
```

Use concurrency for independent work that spends time waiting. Sequential
mapping can be faster for immediate transformations or small cached file reads;
measure with your native client, payload sizes and latency before choosing a limit.

Results preserve input order. Set `unordered: true` to deliver in completion
order when rows are independent. Ordered output can wait behind a slow earlier
item. Both modes bound started-but-not-delivered mappings to `N`, including
completed results waiting for delivery; the bound counts values, not their byte
sizes or memory already owned by the source. Use `runForEach`, `runFold`, or
`runDrain` for incremental consumption; `runCollect` retains the output array.

Work starts on demand. The next pull refills the window, so `take(1)` can start
up to `N` mappings but starts no replacement after receiving its final value.
Concurrent mapper work has a local Scope per item: resources acquired inside a
mapper are released before that mapped value is delivered. Return computed
values; share longer-lived services through an outer Context or ManagedRuntime.

Mapping fails fast. A failure interrupts and awaits the admitted work, then
closes the source before following work or outer recovery. Cleanup failures
remain in the Cause after the primary failure and report `isCleanup()`. External
side effects already completed are not rolled back. To continue past expected
per-row failures, call `result()` on each mapped Effect. It turns the row's
expected failure into a `Result` value, so the batch continues:

```boxlang
outcomes = Stream::fromArray( userIds ).mapEffect(
	id => loadProfile( id ).result(),
	{ concurrency: 8, unordered: true }
);
```

Each element is a `Result`: `isSuccess()` carries the profile and `isFailure()`
carries that row's expected error. `result()` follows the
[typed recovery rule](error-model.md#typed-recovery). A defect, interruption
alone or retained cleanup failure still stops the batch. For the stricter
handling of mixed Causes in finite collections, see
[result mode](concurrency.md#collections).

Early termination and cancellation await mapper cleanup before source release.
Resources acquired during upstream pulls also remain available until admitted
mappers and their cleanup finish. As with other Effect concurrency,
non-cooperative work can delay that boundary; use the native operation's own
deadlines where appropriate. `concurrency: 1` is the sequential path, with its
resource lifetime.

## Merging pull-based sources

`stream.merge( other )` and `Stream::mergeAll( streams, { concurrency: N } )`
fan in independent pull-based sources. A feed endpoint can combine a paged HTTP
API, a file reader and a JDBC cursor into one stream, and stop cleanly when the
client takes only the first page. For example, given application functions that
return Streams:

```boxlang
feed = Stream::mergeAll( [ apiPages( query ), fileLines( path ), auditRows( since ) ] )
	.take( pageSize )
	.runForEach( item => writeItem( item ) );

Effect::runSync( feed );
```

Each source keeps its own order; values from different sources interleave in
arrival order. The merged Stream ends after every source ends. `concurrency`
limits how many sources are open at once (default: all of them); later sources
open in declaration order as earlier ones end. It must be a positive whole number.

Admission follows the same delivery-counted window as concurrent mapping, with
`N` equal to the concurrency. Each active source has one slot, held while its
pull runs, while its value waits for delivery, and after delivery until the next
downstream pull. A source therefore never runs more than one value ahead, and a
slow consumer stops all source pulls rather than building a backlog. Like
`take(1)` after concurrent mapping, an early `take` may start up to `N` pulls but
starts no replacement after its final value.

Each source runs with the consumer's Context in its own lifetime: resources
acquired during its pulls stay available until that source closes. The first
source failure to complete fails the merged Stream, even past a source blocked
earlier. A failure, an early `take`, or interruption stops admission, interrupts
and awaits the admitted pulls, and closes every opened source before following
work or recovery. Release failures remain in the Cause once each. Queue sources
own no Queue, and PubSub sources own only their subscription.

Each active source waits on its own Fiber between pulls. On the default
`io-tasks` executor those waits are cheap; on a bounded executor, keep the total
of active sources across nested merges below the pool size (see
[Concurrency](concurrency.md)).

For push-based producers, a multi-producer Queue consumed with
`Stream::fromQueue` already fans in without merge. Use merge for pull-based
sources, which would otherwise each need a hand-written pump Fiber and Queue
with no bound on what is buffered.

## Sequential operators

`takeWhile(predicate)` excludes the first rejected value and stops further
pulls; its cursor still closes on early completion. `scan(initial, reducer)`
emits the initial accumulator before pulling, then every updated accumulator.
Treat the seed and results as immutable; use `Stream::suspend(() => ...)` to
allocate a fresh mutable seed if needed. Synchronous callback exceptions are
defects, just as with `map`.

`grouped(size)` emits native arrays with up to a positive whole `size` values.
It fills one group on demand across source batches, emitting a final partial
group only at normal completion. Source failure keeps its Cause and discards
an unfinished group. It retains at most the current source batch and one group;
it never reads ahead for a later group.

```boxlang
batches = Stream::fromArray( [ 1, 2, 3, 4, 5 ] ).grouped( 2 );
// runCollect yields [ [1, 2], [3, 4], [5] ]
progress = Stream::fromArray( [ 1, 2, 3 ] ).scan( 0, ( total, value ) => total + value );
// runCollect yields [0, 1, 3, 6]
```

Repeated `concat` is cheap and stack-safe: each append is constant work, and a
consumer still opens sources one at a time, closing the previous cursor before
opening the next.

`catchAll` replaces the Stream after an expected failure, following the
[typed recovery rule](error-model.md#typed-recovery); use `catchCause` when
recovery deliberately includes defects, interruption, or retained cleanup.
Either recovers at most once per consumption, so a failure of the replacement
Stream propagates, and opens the replacement only after the failed source has
closed; if that release fails, the original Cause propagates with the cleanup
failure instead. `provide` keeps services visible during source acquisition,
every pull, and release.

## Batch by size or time

A Queue may stay open all day. With `grouped(100)` a single record can wait
for 99 more. Use `groupedWithin` to deliver a partial batch while the
producer is quiet.

```boxlang
writes = Stream::fromQueue( inbox )
	.groupedWithin( 100, 5, "seconds" )
	.runForEach( batch => saveBatch( batch ) );
```

The first item starts the timer. The batch becomes ready when it reaches
100 items or five seconds pass, whichever comes first. Idle time before the
first item produces no batches. A slow consumer can delay delivery. If an
outstanding pull supplies the next batch's first item during that delay,
its wait counts toward the new deadline. An expired batch is delivered on
the next request before pulling another item. A pull that completes alongside
the timer contributes its item exactly once.

Normal completion flushes a nonempty partial batch. Source failure propagates
without delivering pending items as a successful batch. Pending pulls stay
bounded, and closing stops and awaits outstanding work and timers before
releasing the source. For JDBC, keep each batch's
[transaction](native-integrations.md#jdbc-and-transactions) synchronous.

## Queue and PubSub bridges

`Stream::fromQueue(queue)` requests one value at a time and does not own the
Queue. After shutdown, buffered values drain and `QueueShutdown` becomes normal
stream completion.

`Stream::fromPubSub(pubSub)` acquires one subscription per consumption and
unsubscribes it on every exit. Hub or subscription shutdown is normal stream
completion. The Stream never shuts down the PubSub itself. Because pulls are
demand-driven, a bounded PubSub naturally backpressures publishers at the
slowest active Stream consumer.

# Retry, Repeat, and Timeout

`Schedule` is an in-process recurrence policy, not a replacement for BoxLang
Scheduler or Scheduled Tasks.

```boxlang
request.retry( Schedule::recurs( 3 ) );
polling.repeat( Schedule::spaced( 1, "seconds" ) );
request.timeout( 5, "seconds" );
```

`retry` follows the [typed recovery rule](error-model.md#typed-recovery): it
retries only a Cause that typed recovery would handle, so defects and retained
cleanup failures propagate unchanged. `repeat` continues after success and
returns the final successful value; any failure stops it. Both accept a
Schedule or the shorthand `{ times: n }`, which means `Schedule::recurs( n )`.

Available constructors are `recurs`, `spaced`, `fixed`, `exponential`, `during`,
and `cron`. `spaced( duration )` waits the full duration **after an execution
completes**. `fixed( duration )` targets recurrence start times at a fixed
interval. When an execution overruns its next target, the next iteration begins
without an additional delay and missed iterations are not replayed; that
restart becomes the new interval anchor. With a 10 ms interval and a first
execution finishing at 35 ms, starts are 0, 35, then 45 ms when subsequent work
is instantaneous, rather than several starts at 35 ms.

Schedules can be composed with `and`, `or`, `whileInput`, `untilInput`,
`maxDelay`, `upTo`, `addDelay`, and `jittered`. `and` continues while both
policies continue and waits the longer delay; `or` continues while either does
and waits the shorter delay among those continuing. `whileInput` and
`untilInput` test the latest expected error for `retry`, or the latest success
value for `repeat`:

```boxlang
policy = Schedule::exponential( 100 )
	.jittered( 0.8, 1.2 )
	.whileInput( error => error.retryable );
```

Cap backoff and limit retries by composing a maximum wait with a recurrence
count:

```boxlang
policy = Schedule::exponential( 250 )
	.maxDelay( 10000 )
	.and( Schedule::recurs( 5 ) );

retried = Effect::scoped( oneAttempt ).retry( policy );
```

This allows at most five retries after the initial attempt. `maxDelay` caps
each computed wait, not the execution time or total elapsed retry budget; use
[`upTo`](#total-time-budgets) for that. It accepts the same units as the
constructors and returns a new policy without changing its source. A zero cap
removes waits while retaining the underlying continuation decision. Wrapping
each attempt in `scoped` releases that attempt's resources before its retry
wait; wrapping the entire retry instead retains them until the complete retry
program finishes.

Modifiers apply in composition order. Put `maxDelay` after `jittered`, `and`,
or `or` when the cap must include their computed delays. A later modifier can
increase a previously capped wait. When a `fixed` schedule's wait is shortened,
its next interval is measured from the capped start; an uncapped wait or an
overrun restart keeps the normal fixed anchor.

## Total-time budgets

`maxDelay` limits one wait. To stop retrying or repeating once a total amount of
Clock time is spent, add a budget. `Schedule::during( duration, unit )` continues
while the time elapsed since the first run started is under the budget, with zero
delay. `upTo( duration, unit )` is shorthand for `.and( Schedule::during( ... ) )`:

```boxlang
policy = Schedule::exponential( 250 )
	.maxDelay( 5, "seconds" )
	.upTo( 30, "seconds" );

retried = oneAttempt.retry( policy );
```

Elapsed time starts when the retry or repeat begins and reads the same runtime
Clock as the delays, so time spent running attempts counts, and `TestClock` proves
the behavior without sleeping. The budget is checked only when the next recurrence
is decided, after the previous attempt completes. A decision made at 29.9 seconds
still permits one more attempt, which may run past the budget.

`upTo` is not `timeout`. A budget **stops scheduling new attempts** and never
interrupts one that is running; the attempt finishes and its failure or value is
returned. `timeout` is a hard deadline for the whole effect that requests
interruption of the in-flight attempt. Combine them when both limits matter:

```boxlang
guarded = oneAttempt
	.timeout( 5, "seconds" )
	.retry( Schedule::spaced( 1, "seconds" ).upTo( 30, "seconds" ) );
```

Here each attempt is cut off after five seconds, and no new attempt starts once 30
seconds have elapsed. The native alternatives cover different jobs: BoxFuture
`orTimeout` bounds one future, and the BoxLang Scheduler is calendar-only.

Custom drivers and tests can call `next` directly. Its optional fifth argument,
`startedAt`, is the Clock time in milliseconds when the first run started. It
defaults to `nowMillis`, so Schedules without budgets decide identically with or
without it:

```boxlang
decision = Schedule::during( 100 ).next( 0, null, 0, 120, 0 );
// decision.continue is false: 120 ms have elapsed against a 100 ms budget
```

## Cron-aligned waits

`Schedule::cron( expression, timezone )` waits until the next fire time of a cron
expression. It wraps BoxLang's native `CronExpression`, so it accepts the
five-field Unix and six-field Quartz forms the native Scheduler accepts. The
optional `timezone` is a Java zone name such as `America/New_York`; it defaults
to the system timezone.

**The BoxLang Scheduler still owns recurring jobs.** `cron` only computes a delay
for a retry or repeat inside one run. It registers no task, persists nothing, and
adds no overlap or catch-up policy. To run work on a calendar, use a Scheduler
task and keep `Schedule` for retries within that task.

Two in-run workflows fit it. After a vendor's rate-limit window is spent, a retry
waits for the next top of the hour instead of backing off blindly:

```boxlang
import models.effect.Schedule@bxeffect;

nextHour = Schedule::cron( "0 * * * *", "UTC" ).and( Schedule::recurs( 3 ) );
retried = callVendor().retry( nextHour );
```

A poller started through `ManagedRuntime.runFork` repeats at weekday 09:00 inside
that one run, with no Scheduler task registered:

```boxlang
weekdayMornings = Schedule::cron( "0 9 * * 1-5", "America/New_York" );
poller = pollInbox().repeat( weekdayMornings.upTo( 7, "days" ) );
fiber = managedRuntime.runFork( poller );
```

The delay is measured from the runtime Clock, so a fire time equal to the current
time counts as spent and the next one is used. The recurrence count, value, and
start time do not change the delay. Calendar math runs in the supplied zone and
the delay is real elapsed time, so a daylight-saving shift lengthens or shortens
the wait. An expression with no fire time inside the native four-year search
horizon, such as `0 0 31 2 *`, stops the Schedule. A malformed expression or an
unknown timezone throws `bxeffect.InvalidScheduleException` when the Schedule is
built, not when it runs. Bound a cron Schedule with `recurs`, `upTo`, or
`whileInput`, since on its own it repeats indefinitely.

`TestClock` starts at the epoch, so under test the first fire time is computed
from 1970-01-01T00:00Z. Advance the clock to the instant you want, then assert
the delays:

```boxlang
import models.effect.Schedule@bxeffect;

hourly = Schedule::cron( "0 * * * *", "UTC" );
decision = hourly.next( 0, null, 0, 20 * 60000 );
// decision.delay is 2400000: 40 minutes remain until 01:00
```

## Adding to delays

`addDelay( fn )` adds `fn( recurrence, value )` milliseconds to each delay. A
negative result shortens the wait, but the total never drops below zero, and the
continuation decision is unchanged. A callback returning a non-number is a defect
reported as `bxeffect.InvalidScheduleException`. A `fixed` Schedule whose wait
changes measures its next interval from the adjusted start, as with `maxDelay`.

The motivating case is honoring a server's `Retry-After`. Derive the extra wait
from the expected error value, which for `retry` is the failure itself:

```boxlang
import models.effect.Schedule@bxeffect;

policy = Schedule::exponential( 200 )
	.maxDelay( 10, "seconds" )
	.addDelay( ( recurrence, error ) =>
		error._tag == "HttpStatusError" && structKeyExists( error, "retryAfterSeconds" )
			? error.retryAfterSeconds * 1000
			: 0
	)
	.and( Schedule::recurs( 5 ) )
	.upTo( 1, "minute" );
```

Modifiers apply in composition order: `addDelay` after `maxDelay` can exceed the
cap, while `maxDelay` after `addDelay` caps the sum. See the
[Retry-After recipe](native-integrations.md#honoring-retry-after) for the full
HTTP flow.

## Timeouts

`timeout( duration, unit )` is a first-completion race (`raceFirst`) of the
source against a Clock delay. When the delay wins it fails with
`{ _tag: "TimeoutError", duration, unit }` and requests interruption of the
source.

`timeoutOption( duration, unit )` is the same race, but reports the deadline as
absence instead of a `TimeoutError`: the Effect succeeds with a present native
`Attempt` when the source completes first and an empty `Attempt` when the delay
wins. Source failures and defects keep their own channels, so an expected error
that happens to carry the `TimeoutError` tag is never mistaken for the
deadline, which `timeout().catchTag( "TimeoutError" )` cannot tell apart.

A BoxLang `Attempt` cannot hold `null`, so a source that succeeds with `null`
also reads as empty: `timeoutOption` cannot tell a `null` success from a missed
deadline. When a `null` success matters, use `timeout` and recover its tag
instead:

```boxlang
lookup = findOptionalRecord( id ).timeout( 2, "seconds" ).catchTag(
	"TimeoutError",
	error => Effect::succeed( { timedOut: true } )
);
```

The source's `null` then arrives as `null`, and only the deadline becomes the
fallback value.

```boxlang
recommendations = Effect::tryBoxFuture(
	try: () => http( recommendationsUrl ).get().timeout( 10 ).sendAsync(),
	catch: error => { _tag: "RecommendationsError", message: error.message }
).timeoutOption( 2, "seconds" );

page = recommendations.map( panel => renderPage( panel.isPresent() ? panel.get() : "" ) );
```

The slow panel is simply absent past its deadline and the page renders without
it. Past the deadline the pending native future is cancelled, which is
interruption, so the outcome is an empty `Attempt` rather than a transport
error. BoxFuture's `completeOnTimeout` supplies a fallback value but neither
interrupts the Effect nor runs its finalizers; `timeoutOption` interrupts the
source and awaits them.

Timeouts are **cooperative**. The runtime interrupts and awaits the losing
Fiber, including its finalizers, before returning. Synchronous user code that
ignores cancellation and slow cleanup can therefore extend execution beyond
the configured duration. A timeout does not abandon resources or forcibly stop
arbitrary code. Configure native HTTP/client/database deadlines as well when
the underlying operation needs its own limit.

## Clock and deterministic tests

Delays use the runtime Clock; the default live Clock delegates to BoxFuture's
native delayed executor. Live `Clock.now()` measures monotonic milliseconds
using `System.nanoTime()`, anchored to wall time when that Clock instance is
created, so wall-clock adjustments do not change recurrence delays. It is an
elapsed-time clock, not an authoritative timestamp source; use native BoxLang
date/time APIs for calendar timestamps.

For deterministic TestBox coverage, supply a `TestClock` when constructing a
runtime and advance it explicitly. Every Schedule, `sleep`, and `timeout` then
runs on simulated time without wall-clock waiting:

```boxlang
import models.effect.EffectRuntime@bxeffect;
import models.effect.testing.TestClock@bxeffect;

clock = new TestClock();
runtime = new EffectRuntime( { clock: clock } );
fiber = runtime.runFork( Effect::sleep( 5, "seconds" ) );

clock.advance( 5, "seconds" );
fiber.join();
```

`TestClock` is published test support for applications and modules that use BX
Effect. It does not depend on TestBox, replace BoxLang Scheduled Tasks, or
create an application scheduler.

A zero-duration TestClock sleep completes immediately, so count-only recurrence
needs no explicit clock advancement.

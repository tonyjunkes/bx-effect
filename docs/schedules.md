# Retry, Repeat, and Timeout

Use `Schedule` to control attempts within one run. Let the BoxLang Scheduler
start recurring jobs. Durations default to milliseconds.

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

The budget starts with the initial attempt and includes work and waits.
Before sleeping, the runtime checks the final delay, including backoff,
jitter and any server-requested wait. It skips a delay that would put the
next start at or beyond the deadline. It checks again on waking in case the
clock advanced further. In either case, `retry` returns the last expected
failure and `repeat` returns the last successful value. At second 59 of a
60-second budget, a request to wait 120 seconds ends the retries immediately.

The runtime uses the delay after **all** modifiers, including ones after
`upTo`. A later `maxDelay` can shorten a wait enough to fit. A later
`addDelay` can put it over budget. With `and`, the earlier deadline applies.
With `or`, either continuing policy can permit a start, and each policy's delay
is checked against its own budget. To limit the whole choice, put `upTo` after
`or`.

A running attempt may finish after the budget. Its value or failure still
counts. To request interruption of an active attempt, add a timeout.

```boxlang
guarded = oneAttempt
	.timeout( 5, "seconds" )
	.retry( Schedule::spaced( 1, "seconds" ).upTo( 30, "seconds" ) );
```

Here each attempt gets its own five-second timer. If it expires, the runtime
requests interruption and awaits cleanup. No retry starts at or after 30
seconds. Putting `timeout` outside `retry` instead starts one timer for the
whole sequence.

Custom drivers and tests can call `next` directly. Its optional fifth argument,
`startedAt`, is the Clock time in milliseconds when the first run started. It
defaults to `nowMillis`. The `continue` flag describes the policy at decision
time. A budgeted decision also carries an absolute `deadline` in Clock
milliseconds. A custom driver must check that the final delay fits strictly
before that deadline and check the clock again on waking.

```boxlang
decision = Schedule::spaced( 25 ).upTo( 100 ).next( 0, null, 0, 90, 0 );
// The policy still continues at 90 ms, but a start at 115 ms is too late.
canWait = decision.continue && 90 + decision.delay < decision.deadline;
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

If the timer wins and cleanup succeeds, the page receives an empty Attempt.
The runtime requests cancellation of the active future. The HTTP client
determines how far cancellation reaches. A failed release still propagates.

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

Supply a `TestClock` to test time without TestBox or a real delay. This
example registers a wait directly before advancing the clock.

```boxlang
import models.effect.EffectRuntime@bxeffect;
import models.effect.testing.TestClock@bxeffect;

testTime = new TestClock();
runtime = new EffectRuntime( { clock: testTime } );
pending = runtime.clock().sleep( 5, "seconds" );
println( testTime.pendingCount() ); // 1
testTime.advance( 5, "seconds" );
println( testTime.pendingCount() ); // 0
```

When testing a program started with `runFork`, wait for `pendingCount()`
to show that the Fiber registered its sleep before advancing time. Bound
that wait in your test harness. Zero-duration sleeps complete immediately.

# Runtime Observability

Use an observer to correlate events from one run, measure duration and
identify waits. Observation is off by default. Pass a function receiving
`(eventName, details)` or an object with `onEvent(eventName, details)` to
`new EffectRuntime( { observer: listener } )` or
`ManagedRuntime::make( live, { observer: listener } )`.

A custom observer can see application data in Exits and Causes. Select the
metadata you need. For ordinary logging use the
[native adapter](#native-logger-adapter).

Every event has a `details.runId`. Each execution gets a fresh ID, even when
it reuses the same runtime and program. Child Fibers, concurrent collection
branches and finalizers keep that ID. Events inside a Fiber also carry
`details.fiberId`, matching the handle's `id()`. Callbacks run inline and
may overlap across Fibers, so keep them short and use thread-safe storage.

| Event | What to inspect |
| --- | --- |
| `runtime:started` | `runId` for correlating later events |
| `effect:suspended` / `effect:resumed` | `instruction` identifies the wait. Resumption includes `durationMs`. |
| `fiber:started` | `fiberId` |
| `fiber:completed` / `fiber:interrupted` | `fiberId`, terminal `exit` and `durationMs` since admission |
| `retry:scheduled` | `recurrence`, `delay`, and `unit` |
| `scope:closing` / `scope:closed` | `exit` before and after cleanup. The closed event includes cleanup `durationMs`. |
| `defect:unhandled` | Terminal `cause` and its `defects` |
| `runtime:completed` | Final `exit` and `durationMs` including cleanup |

For a run, `runtime:started` occurs first. Scope closing and closed events
precede `runtime:completed`. Compare the two Scope outcomes to identify
failures during finalization. Use the run identifier to separate concurrent
requests. A ManagedRuntime's shared application Layer build has its own ID
because multiple requests can await it. Closing the application Scope has
a separate ID and reports cleanup and completion without starting a new run.

Durations use monotonic elapsed milliseconds, including fractions, independent
of the injected Clock. A wait can return immediately. Look for `AsyncFuture`,
`TryFuture`, `Sleep`, `SemaphoreAcquire`, `QueueOffer`, `QueueTake`,
`PubSubPublish`, `PubSubSubscribe`, `PubSubTake`, `AwaitLayerBuild` or
`AwaitCompletion` (a collection or race waiting for a child). A future
factory that throws before the wait emits only `effect:resumed` with zero
wait duration.

For example, to report the duration of each Queue take without printing
the message being consumed, filter the resumption events.

```boxlang
import models.effect.EffectRuntime@bxeffect;

runtime = new EffectRuntime( {
	observer: ( eventName, details ) => {
		if ( eventName == "effect:resumed" && details.instruction == "QueueTake" ) {
			println( "#details.runId# waited #details.durationMs# ms" );
		}
	}
} );
```

Terminal Fiber events describe completed or interrupted work. A child that
fails still has a terminal event. Its parent can inspect or recover the
failure before the run ends.
`defect:unhandled` reports defects that reach a runtime boundary. A defect
recovered before that boundary produces no unhandled-defect event there.

Sequential `forEach` and `all` (concurrency 1, the default) run their items inline
and emit no per-item Fiber events. Concurrent `forEach` and
`all` create child Fibers, so their branches emit Fiber events.

`Effect::scoped` emits closing/closed events for its local Scope without
reporting a Fiber terminal event. A defect recovered outside the local Scope
remains recovered and is not reported as unhandled.

Ordinary observer failures cannot change the outcome or prevent cleanup.

## Native logger adapter

`LoggingObserver::make( target, levels )` writes the event name and only the
available scalar fields `runId`, `fiberId`, `instruction`, `durationMs`,
`recurrence`, `delay` and `unit`. It never serializes an Exit, Cause, defect,
service, success value or error payload.
Supply an existing logger with `trace`, `debug`, `info`, `warn` and `error`
methods or a named BoxLang `writeLog` target.

```boxlang
import models.effect.EffectRuntime@bxeffect;
import models.effect.observability.LoggingObserver@bxeffect;

runtime = new EffectRuntime( {
	observer : LoggingObserver::make( "application", {
		"*" : "debug",
		"defect:unhandled" : "error"
	} )
} );
```

`levels` maps event names to `trace`, `debug`, `info`, `warn`, or `error`, with
`"*"` as the fallback. Without overrides, `defect:unhandled` logs at `error`,
`fiber:interrupted` at `warn`, `retry:scheduled` at `debug`, and every other
event at `info`, including the frequent `fiber:started` and `effect:suspended`
events; lower `"*"` to keep a busy application's info log readable. An invalid
level throws `bxeffect.observability.InvalidLoggingObserverLevelException`.

The adapter configures no logger, appender, or interceptor, and it contains its
own formatting and logger failures. See BoxLang's
[logging configuration](https://boxlang.ortusbooks.com/getting-started/configuration/logging)
for logger ownership.

## Metrics counters

[`examples/observability/MetricsObserver.bx`](https://github.com/tonyjunkes/bx-effect/blob/main/examples/observability/MetricsObserver.bx)
shows an application-owned observer that counts terminal Fiber events as
`bxeffect.fibers.completed`, `bxeffect.fibers.failed` (a completed Fiber whose
Exit is a failure), and `bxeffect.fibers.interrupted`. The application supplies
the function that records one counter increment, so BX Effect needs no metrics
dependency:

```boxlang
import examples.observability.MetricsObserver;
import models.effect.EffectRuntime@bxeffect;

runtime = new EffectRuntime( {
	observer: MetricsObserver::make( ( counterName ) => {
		myMetrics.increment( counterName );
	} )
} );
```

An exception from the recording function is contained and changes no Exit or
cleanup.

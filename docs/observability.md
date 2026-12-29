# Runtime Observability

Use an observer to correlate events from one run, measure duration and
identify waits. Observation is off by default. Pass a function receiving
`(eventName, details)` or an object with `onEvent(eventName, details)` to
`new EffectRuntime( { observer: listener } )` or
`ManagedRuntime::make( live, { observer: listener } )`.

A custom observer can see application data in Exits and Causes. Select the
metadata you need. For ordinary logging use the
[native adapter](#native-logger-adapter).

| Event | What to inspect |
| --- | --- |
| `runtime:started` | Run identity for correlating later events |
| `effect:suspended` / `effect:resumed` | Wait information, for example a native future or clock delay |
| `fiber:started` | `fiberId` |
| `fiber:completed` / `fiber:interrupted` | `fiberId`, terminal `exit` |
| `retry:scheduled` | `recurrence`, `delay`, and `unit` |
| `scope:closing` / `scope:closed` | `exit`: the outcome before cleanup at closing, including cleanup failures at closed |
| `defect:unhandled` | Terminal `cause` and its `defects` |
| `runtime:completed` | Final `exit` and run duration |

For a run, `runtime:started` occurs first. Scope closing and closed events
precede `runtime:completed`. Compare the two Scope outcomes to identify
failures during finalization. Use the run identifier to separate concurrent
requests and the suspension and resumption events to investigate slow waits.

Terminal Fiber events describe completed or interrupted work.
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

`LoggingObserver::make( target, levels )` writes event metadata by default.
It omits application payloads, including success values and error contents.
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

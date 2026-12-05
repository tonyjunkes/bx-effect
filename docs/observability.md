# Runtime Observability

A runtime reports diagnostic events to an optional observer. Observation is off
by default and needs no module setting, interceptor, logger, or telemetry
dependency.

Pass an observer when constructing an `EffectRuntime` or a `ManagedRuntime`
(`ManagedRuntime::make( layer, { observer: ... } )`). It is either a function
receiving `( eventName, details )` or an object with an
`onEvent( eventName, details )` method:

```boxlang
import models.effect.EffectRuntime@bxeffect;

runtime = new EffectRuntime( {
	observer: ( eventName, details ) => writeLog(
		text: "BX Effect event: #eventName#",
		type: "information"
	)
} );
```

| Event | Details |
| --- | --- |
| `runtime:started` | Empty struct |
| `effect:suspended` / `effect:resumed` | `instruction`: `AsyncFuture`, `TryFuture`, or `Sleep` |
| `fiber:started` | `fiberId` |
| `fiber:completed` / `fiber:interrupted` | `fiberId`, terminal `exit` |
| `retry:scheduled` | `recurrence`, `delay`, and `unit` |
| `scope:closing` / `scope:closed` | `exit`: the outcome before cleanup at closing, including cleanup failures at closed |
| `defect:unhandled` | Terminal `cause` and its `defects` |
| `runtime:completed` | Final `exit` |

For one runtime execution, `runtime:started` occurs first; closing/closed scope
events occur before `runtime:completed`. The observer receives diagnostic
snapshots only. It cannot control scheduling or mutate runtime state.

Fiber terminal events apply to forked execution. `defect:unhandled` is emitted
when a run or a Fiber ends with a Cause containing a defect; recovery inside that
run or Fiber prevents the event. A forked Fiber's end is its own boundary, so a
child that dies emits the event even if its parent later recovers the joined
defect.

Sequential `forEach` and `all` (concurrency 1, the default) run their items inline
and emit no per-item Fiber events. Concurrent `forEach` and
`all` create child Fibers, so their branches emit Fiber events.

`Effect::scoped` emits closing/closed events for its local Scope without
reporting a Fiber terminal event. A defect recovered outside the local Scope
remains recovered and is not reported as unhandled.

Exceptions thrown by an observer are swallowed; only fatal throwables, such as
`VirtualMachineError` or thread interruption, propagate. An observer therefore cannot change an Effect
result or prevent finalizers.

## Native logger adapter

`LoggingObserver::make( target, levels )` writes each event, with its details
serialized as JSON, to an existing logger object (with `trace`, `debug`,
`info`, `warn`, and `error` methods) or to a named BoxLang `writeLog` target:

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

[`examples/observability/MetricsObserver.bx`](../examples/observability/MetricsObserver.bx)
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

# Migrating from 2.x to 3.0

Use BoxLang 1.20.1+ and Java 21+. The package is still `bx-effect`, the
module is `bxeffect` and existing imports keep their paths. Coming from 1.x?
Apply the [2.0 changes](migrating-to-2.0.md) first.

**Review every Fiber call, including shutdown hooks.** A standalone
`worker.interrupt()`, `worker.join()` or `worker.await()` still parses but
now constructs an Effect. Discarding it does nothing.

| Previous use | 3.0 |
| --- | --- |
| Block for a value or Exit | Use `joinSync()` or `awaitSync()` at the boundary. Both wait through cleanup even after cancellation. Inside a program, compose `join()` or `await()` with `flatMap`. |
| Signal cancellation immediately | Use `requestInterrupt()`. To wait through cleanup, compose `interrupt()` or call `interruptSync()`. `awaitTermination()` still waits without requesting cancellation. |
| `program.forkDetach()` | Start an application worker with `runtime.runFork( program )` on a ManagedRuntime. Closing rejects work with `ManagedRuntimeClosed`. Within a run use `fork()` or `forkIn( outerScope )`. |
| `Effect::race( programs )` or `Effect::raceFirst( programs )` | Use `raceAll( programs )` for first success or `raceAllFirst( programs )` for first completion. The two-input forms are `race( a, b )` and `raceFirst( a, b )`. |
| `Layer::scoped( tag, effect )` | Use `Layer::effect( tag, Effect::acquireRelease( acquire, release ) )`. Keep an existing acquisition Effect as is. |
| `layer.provide( program )`, raw Layer builders or manual Scope mutation | Use `program.provide( layer )`, ordered `Layer::merge`, `Effect::scoped` and resource combinators. |

A [Layer provision](services-and-layers.md) now stops and awaits ordinary
children and releases local resources before its services. Supplying existing
bindings only changes visibility. A Stream keeps one Layer lifetime through
open, pulls and close per consumption. Workers in a longer-lived Scope use
that owner's bindings. Pass durable IDs and resolve services in the worker.

`all` and `forEach` still default to sequential, fail-fast execution.
[Result mode](concurrency.md#collections) preserves expected failures by item.
[Time budgets](schedules.md#total-time-budgets) now reject waits reaching the
deadline and check again on waking. Running attempts may finish later.
The logging adapter writes metadata by default.

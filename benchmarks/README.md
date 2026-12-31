# Benchmarks

Use these local BoxLang programs for performance questions. CI checks behavior
with TestBox and keeps profiling separate. No benchmark depends on a specific
Git revision. Run from the [prepared checkout](../CONTRIBUTING.md#prepare-and-test)
with the isolated module link and coverage off.

## Application comparison

```bash
boxlang --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/applicationBench.bxs
```

Start here for request, service and import costs. Use a HotSpot JDK 21+.
The console reports median nanoseconds per operation, operations per second
and allocated bytes per operation. The final `REPORT` line contains the raw
batch measurements, work counts, module path and runtime details.

To compare revisions, run the **same** script and support class against
each prepared checkout on the same machine, JVM, BoxLang and executor.
Alternate which runs first over at least three fresh JVM pairs. Check the
module paths, work counts and native controls. Compare the medians of
paired percentage changes. Repeat noisy samples and investigate consistent
slowdowns above 10%. A wrong result, escaped worker or missed release
invalidates the comparison regardless of speed.

### What each operation includes

| Scenario | Timed work and checks |
| --- | --- |
| `native.success`, `native.failure` | Read one order, parse JSON, price it or report invalid input, and close the reader in `finally`. |
| `construct.*`, `request.fresh.*`, `request.reuse.*` | Build a scoped order description, build and run it, or run a prebuilt description. Each batch checks 32 totals or typed failures and 32 releases. Construction runs its checks after timing. |
| `request.observed.*` | Reuse the same program with a counting observer. Compare with `request.reuse.*` for the default disabled path. |
| `native.early`, `stream.early` | Read three JSON rows from a fresh reader and close it. Eight consumptions must stop before the invalid fourth row. |
| `native.delayed`, `bounded.delayed` | One import of 12 ordered calls with 3 ms simulated I/O each. A latch fills the first window. Check actual peak four, all results and all slot releases. Native BoxFutures run in fixed groups of four. Bounded `forEach` can refill a slot as soon as it becomes free. |
| `service.local` | Provide a pricing Layer for one quote, including build and release. |
| `managed.cold`, `managed.warm` | Create a ManagedRuntime and obtain its first quote, or issue eight quotes after startup. Verify one build and one release per runtime. Close outside timing. Cold refers to application startup within a warmed JVM. |
| `managed.shutdown` | Close while two runs using the same client are waiting on native futures. Check interruption, both finalizers before the single client release, and rejection after close. Worker startup and checks are outside timing. |

Readers use in-memory strings so the import and order comparisons exclude
disk and network variability. Native controls have no structured cancellation,
Cause tracking or managed service ownership. Use `nativeStreamBench.bxs` for
actual file reads and `effectRuntimeBench.bxs` for deep composition.

### Interpreting results

Two warmup batches and five measured batches per scenario all undergo the
same checks. Elapsed time comes from `System.nanoTime()`. Allocation deltas
come from HotSpot's `ThreadMXBean.getTotalThreadAllocatedBytes()` and include
worker threads, harness overhead and background JVM activity. Treat them as
samples. Use the JFR procedure below to investigate allocation sources.

## Focused measurements

Substitute the relevant script in the command above. Most use
`BenchmarkSupport::measure()` for one warmup and five measurements.
Elapsed times use `java.lang.System.nanoTime()`.

| Script | Use it to investigate |
| --- | --- |
| `effectRuntimeBench.bxs` | Deep map, flatMap and Scope chains, alongside a native loop |
| `causeBench.bxs` | Traversing and transforming balanced and skewed failure trees |
| `collectionBench.bxs` | Sequential traversal against a native loop, immediate and delayed work at different concurrency limits |
| `concurrencyBench.bxs` | Fiber joins and first-success races with the first, last or no successful input |
| `contextScopeBench.bxs` | Context lookup, provisioning and finalizers |
| `layerRuntimeBench.bxs` | Shared and independent Layer builds under contention |
| `streamBench.bxs` | Sequential Stream demand, per-value Effects, `groupedWithin`, a provided Layer, repeated pulls, concatenation, Queue consumption and interruption |
| `concurrentStreamBench.bxs` | Skewed delays with sequential, grouped, ordered, unordered and merged streams |
| `nativeStreamBench.bxs` | File reads and stalled consumers at several window sizes. Heap readings are indicative only. |

The concurrent Stream programs check [bounded admission](../docs/adr/0002-bounded-concurrent-stream-admission.md).
Use `tests/boxlang.executor-override.json` to compare executors.

For Java Flight Recorder, use `effectRuntimeProfile.bxs --mode=map` or
`--mode=flatMap`. The script profiles a warmed graph and writes to
`benchmarks/build/`. Use `jfr view hot-methods` and
`jfr view allocation-by-class` to investigate.

## Recorded comparisons

### Why queue notifications

The scan rebuilt a pending list and called `asyncAny` again after each failed
contender. In an all-failed race that visits a quadratic number of entries.
BoxLang 1.20.1's `BoxFuture` extends `CompletableFuture`. Its inherited
[`handle`](https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/util/concurrent/CompletableFuture.html#handle(java.util.function.BiFunction))
receives either the value or the original rejection, including failures that
`asyncAny` can expose as diagnostic structs. The runtime installs one handler
per child. A lock protects the completion queue and installation of a
cancellable `futureNew()` wakeup when empty. Producers signal outside the lock.
The parent still interrupts and awaits children through termination before
releasing resources. The queue avoids repeated scans and preserves fatal
rejections without another task per child.

In the original three paired runs of 128 contenders, median time for the last
winner fell from 234 to 114 ms. All failures fell from 205 to 157 ms. First
winner timings varied (155 vs 160 ms). In a repeat with the scanning interpreter
from `c57bd02`, early winners were within 4% in each pair after warmup.
The current benchmark measures the active implementation only.

### Class lookups

In BoxLang 1.20.1, each `Name::method()` or `new Name()` on an imported class
resolves the class again, which includes a file check on disk. On the machine
below this took about 30 µs, against 5 µs for the work of building an Effect.
Classes on execution paths avoid it by holding references in a `static` block:

- `static.Exit = Exit;` serves static calls: `static.Exit::success( value )`.
- `static.FiberClass = Objects::requireNonNull( Fiber );` serves construction:
  `static.FiberClass.init( ... )`. Passing the import through a Java method
  yields the plain Java class, whose `init()` returns a new object each time.
  Never call `init()` on a held import: BoxLang stores the new object on that
  reference, so concurrent Fibers can receive each other's object.
- A class cannot refer to itself while its `static` block runs. `Effect`, `Exit`,
  `Context` and `LayerMemo` fill `static.self` on first use in `create()`.

Application code pays the same lookup for its own imports. Setting
`"trustedCache": true` in `boxlang.json` skips the file check, at the cost of a
restart to pick up changed source. It cut a five-step Effect built and
run in application code from 0.35 to 0.16 ms.

### 2.0 and 3.0 application samples

On Windows 11 (i9-11900K, Temurin 21.0.12.1, BoxLang 1.20.1+69, `io-tasks`,
coverage off), we compared 2.0 (`b8f9ded`) with 3.0 in six pairs with
alternating order. Each fresh JVM ran two warmups and five timed batches.
Times are medians of JVM medians. Changes are medians of paired percentages,
so they can differ from the ratio of the displayed times. Both sides passed
the work counts above.

| Scenario | 2.0 ms/op | 3.0 ms/op | Time change | Allocated bytes change |
| --- | ---: | ---: | ---: | ---: |
| `bounded.delayed` | 46.560 | 46.547 | -0.0% | -5.6% |
| `construct.failure` | 0.298 | 0.183 | -38.0% | -14.6% |
| `construct.success` | 0.463 | 0.305 | -36.4% | -16.1% |
| `managed.cold` | 4.107 | 2.660 | -36.8% | -13.3% |
| `managed.shutdown` | 2.169 | 1.349 | -37.2% | -26.2% |
| `managed.warm` | 1.896 | 0.900 | -53.7% | -16.3% |
| `native.delayed` | 46.350 | 46.542 | +1.1% | -0.6% |
| `native.early` | 0.043 | 0.051 | +24.1% | +0.0% |
| `native.failure` | 0.097 | 0.077 | -17.0% | +0.0% |
| `native.success` | 0.266 | 0.239 | -11.2% | -0.0% |
| `request.fresh.failure` | 1.753 | 0.897 | -48.1% | -19.2% |
| `request.fresh.success` | 1.970 | 1.549 | -22.5% | -16.6% |
| `request.observed.failure` | 1.357 | 0.924 | -33.0% | -10.5% |
| `request.observed.success` | 1.227 | 0.961 | -23.4% | -9.7% |
| `request.reuse.failure` | 1.438 | 0.780 | -45.1% | -19.9% |
| `request.reuse.success` | 1.246 | 0.771 | -40.5% | -18.1% |
| `service.local` | 3.157 | 1.368 | -54.9% | -10.7% |
| `stream.early` | 6.901 | 2.988 | -57.8% | -21.8% |

The `native.*` rows run no module code and show the noise: up to 24% on the
shortest one. Delayed work is dominated by its simulated I/O.

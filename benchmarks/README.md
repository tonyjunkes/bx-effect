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
| `streamBench.bxs` | Sequential Stream demand, repeated pulls, concatenation, Queue consumption and interruption |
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

### 2.0 and 3.0 application samples

On Windows 11 (i9-11900K, Temurin 25.0.5.1, BoxLang 1.20.1+69, `io-tasks`,
coverage off), we compared 2.0 (`b8f9ded`) with 3.0 (`0ca2d2b`)
in six pairs with alternating order. Each fresh JVM ran two warmups and
five timed batches. Times are medians of JVM medians. Changes are medians of paired
percentages, so they can differ from the ratio of the displayed times.
Both sides passed the work counts above.

| Scenario | 2.0 ms/op | 3.0 ms/op | 3.0 ops/s | Time change | Allocated bytes change |
| --- | ---: | ---: | ---: | ---: | ---: |
| `native.success` | 0.316 | 0.272 | 3,671 | -7.9% | 0.0% |
| `construct.success` | 0.544 | 0.543 | 1,841 | +2.4% | 0.0% |
| `request.fresh.success` | 2.339 | 1.983 | 504 | -11.6% | -4.6% |
| `request.reuse.success` | 1.594 | 1.569 | 637 | +6.7% | -5.3% |
| `request.observed.success` | 1.473 | 2.094 | 478 | +33.7% | +3.0% |
| `native.failure` | 0.099 | 0.098 | 10,197 | +9.8% | 0.0% |
| `construct.failure` | 0.396 | 0.400 | 2,499 | +1.8% | 0.0% |
| `request.fresh.failure` | 2.640 | 2.632 | 380 | -3.4% | -5.8% |
| `request.reuse.failure` | 1.968 | 2.078 | 481 | -0.1% | -6.7% |
| `request.observed.failure` | 2.045 | 2.483 | 403 | +25.2% | +3.4% |
| `native.early` | 0.070 | 0.075 | 13,336 | -7.1% | 0.0% |
| `stream.early` | 9.471 | 9.554 | 105 | -5.1% | -5.8% |
| `native.delayed` | 13.694 | 13.253 | 75 | -3.7% | -0.2% |
| `bounded.delayed` | 22.564 | 22.978 | 44 | +0.8% | -0.6% |
| `service.local` | 4.954 | 4.409 | 227 | -6.2% | -7.5% |
| `managed.cold` | 4.894 | 5.594 | 179 | +6.1% | -1.3% |
| `managed.warm` | 2.189 | 2.724 | 367 | +25.5% | -2.7% |
| `managed.shutdown` | 2.684 | 2.469 | 405 | -4.2% | -19.0% |

In six earlier pairs against 2.0, observed success was the only review
flag at `abbb81d` (+35.6% time, +7.8% bytes). With observers off, fresh
and reused successes took 4.5% and 6.8% longer and allocated 4.6% and
5.4% less, respectively. Native success time changed by +1.3%.

Revision `0ca2d2b` checks the observer type and presence of a Fiber ID once
per diagnostics instance. Only waits and cleanup need a clock read after
the callback. Multiplying nanoseconds by 0.000001 avoids high-precision
division.

Three direct pairs against `abbb81d` repeated just the native, reused and
observed requests with eight warmups and five batches of 64. Observed
success and failure each allocated about 21 KB less per request in every
pair. Observed success time changed by -16%, -15% and +29%. The consistent
saving was allocation. The disabled path is unchanged.

Timing remains sensitive to host load. Native success varied from -19%
to +197% across the six pairs in the table. Three more pairs against 2.0
with eight warmups and five batches of 64 requests or warm quotes showed
`managed.warm` at -9.7%, native success at +22.0% and reused success at
+23.6%. Observed success (+33.5%) and failure (+28.9%) still exceeded
the review threshold. The opt-in path retains a fresh event per callback
for isolation, a UUID for correlation across Fibers and fractional timings
through cleanup. These samples cannot isolate the cost of each guarantee.

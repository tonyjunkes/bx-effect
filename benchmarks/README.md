# Benchmarks

The benchmark scripts are local comparison tools with correctness checks. They
are not CI timing gates. Each benchmark measures one subsystem through
`BenchmarkSupport::measure()`: one warmup, then five timed samples, reporting
minimum and median elapsed milliseconds. Checks that count side effects (Layer
builds, Scope releases) derive their expected totals from the configured warmup
and sample counts, and every benchmark prints the executor the runtime resolved.

| File | Scenarios | Subsystem |
| --- | --- | --- |
| `effectRuntimeBench.bxs` | 100,000-node `map` and `flatMap` chains against a native loop; 5,000 nested `Effect::scoped` lifetimes | Interpreter, local Scopes |
| `effectRuntimeProfile.bxs` | Java Flight Recorder capture of a prebuilt, warmed `map` or `flatMap` graph (a profiling tool, not a timed benchmark) | Interpreter |
| `causeBench.bxs` | `mapFailures`, `failures` and `pretty` over balanced and skewed 4,096-leaf Cause trees | Causes |
| `collectionBench.bxs` | Sequential `forEach` over 10,000 values against a native loop; `all` over 1,000 immediate Effects at concurrency 1, 8, 9, 16, 32, 128 and unbounded; `all` over 96 Effects delayed 3 ms at 1, 8, 9, 16 and unbounded; bounded `forEach` with `discard: true` | Collections |
| `concurrencyBench.bxs` | 1, 8, 64 and 256 delayed branches under unbounded `all`, with elapsed time checked against the delay | Fibers, executor |
| `concurrentStreamBench.bxs` | Sequential, grouped-`forEach`, ordered and unordered `mapEffect`, and `mergeAll` of eight round-robin partitions, over 96 skewed delayed rows at concurrency 8, checking values and the ordering contract | Streams |
| `contextScopeBench.bxs` | 100,000 Context lookups; 10,000 `provideService` boundaries; 10,000 acquire/release finalizers | Context, Scope |
| `layerRuntimeBench.bxs` | 128 concurrent branches with nested provides reusing one enclosing build per run, and 128 sibling provides building one copy each | Layers |
| `managedRuntimeBench.bxs` | 128 `ManagedRuntime` boundaries per sample, with one application Layer build and release | ManagedRuntime |
| `nativeStreamBench.bxs` | The same five scenarios over 256 native 64 KiB file reads; a stalled first item while mapping windows of 8, 32 and 128 fill, and a consumer stalled on its first merged value while merge windows of 8, 32 and 128 fill, each checking exact admission, a full drain of 2,048 reads, and indicative heap readings | Streams |
| `streamBench.bxs` | `mapEffect(...).take(1)` calling its mapper once; 100,000-value mapping; 10,000 repeated pulls; Queue consumption; early interruption; 2,000-way `concat` construction; an indicative retained-memory reading | Streams |

`BenchmarkSupport.bx` holds the shared warmup, sampling and executor helpers,
and the one scenario builder the two concurrent Stream benchmarks share.

`collectionBench.bxs` warms 10,000 native children before it measures, so the
inline and Fiber-based variants start with the same JIT preparation. Its
immediate widths (including 9 and 16, just past 8) isolate runtime
bookkeeping from I/O latency; its
96 × 3 ms delayed section checks the same widths without immediate-work bias.
`concurrencyBench.bxs` instead scales delayed branches against the executor
(1 to 256), so the two files do not overlap.

The concurrent Stream benchmarks back [ADR 0002](../docs/adr/0002-bounded-concurrent-stream-admission.md).
`concurrentStreamBench.bxs` compares sequential mapping, a grouped/bounded
`forEach` workaround, ordered/unordered concurrent mapping and a merge of
sequentially mapped partitions over a skewed delayed workload. Round-robin
partitioning puts every slow row in one partition, so the merge is bounded by
that source rather than by its window. `nativeStreamBench.bxs` compares native file reads through the
same scenarios, then holds the first item while the window fills with 64 KiB
payloads, checks admission, resumes all 2,048 reads, and reports heap usage
before the stall, during it and after draining. Run it in three fresh JVMs:
full-GC requests make the readings indicative, not allocation profiles or
byte-size guarantees for arbitrary sources. These timings describe those
workloads, not arbitrary HTTP latency.

Both Stream benchmarks wait with `fiber.terminationFuture().get( 30000 )`, a
non-public Fiber method, on purpose: `fiber.await()` returns at public
completion, before finalization finishes, so only the termination future makes
the timing include cleanup and lets `drainedHeap` be read after finalization.

## Running

Run benchmarks from the repository root with the isolated test BoxLang home, so
an installed copy of bx-effect cannot shadow the checkout's module:

```bash
box boxlang cli --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/effectRuntimeBench.bxs
```

With a standalone BoxLang install, use `boxlang` in place of `box boxlang cli`.
To measure a non-default executor, use the override config; the printed
`executor=` value confirms which one the runtime resolved:

```bash
box boxlang cli --bx-home .boxlang/test --bx-config tests/boxlang.executor-override.json benchmarks/concurrencyBench.bxs
```

A failed correctness check throws
`bxeffect.benchmarks.BenchmarkFailureException` and exits non-zero.

Capture a Java Flight Recorder profile of a prebuilt graph after its warmup:

```bash
box boxlang cli --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/effectRuntimeProfile.bxs --mode=map
box boxlang cli --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/effectRuntimeProfile.bxs --mode=flatMap
```

Recordings are written under the ignored `benchmarks/build/` directory by
default; `--output`, `--iterations` and `--runs` override the path and sizes. Use
`jfr view hot-methods` and `jfr view allocation-by-class` to inspect them.

## Timing and comparisons

Record elapsed time with imported `java.lang.System.nanoTime()` converted to
milliseconds. `getTickCount()` has produced anomalous CLI readings. Delay
scenarios also require the minimum sample to reach the requested delay, with
1 ms rounding tolerance.

For a performance change, run the affected benchmark three times before and
after the change on the same machine and runtime. Keep a change when the median
improves consistently by roughly ten percent, or when it removes a demonstrable
allocation or complexity problem without materially regressing other
scenarios. Record the BoxLang version, Java version, resolved executor and
machine context with any published result.

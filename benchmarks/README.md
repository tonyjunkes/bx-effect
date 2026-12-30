# Benchmarks

The benchmark scripts are local comparison tools with correctness checks. They
are not CI timing gates. Start with the [application comparison](#application-comparison)
to measure complete operations. The focused benchmarks below use
`BenchmarkSupport::measure()` with one warmup and five timed samples, reporting
minimum and median elapsed milliseconds. Checks that count side effects (Layer
builds, Scope releases) derive their expected totals from the configured warmup
and sample counts, and every benchmark prints the executor the runtime resolved.

| File | Scenarios | Subsystem |
| --- | --- | --- |
| `effectRuntimeBench.bxs` | 100,000-node `map` and `flatMap` chains against a native loop; 5,000 nested `Effect::scoped` lifetimes | Interpreter, local Scopes |
| `effectRuntimeProfile.bxs` | Java Flight Recorder capture of a prebuilt, warmed `map` or `flatMap` graph (a profiling tool, not a timed benchmark) | Interpreter |
| `causeBench.bxs` | `mapFailures`, `failures` and `pretty` over balanced and skewed 4,096-leaf Cause trees | Causes |
| `collectionBench.bxs` | Sequential `forEach` over 10,000 values against a native loop; `all` over 1,000 immediate Effects at concurrency 1, 8, 9, 16, 32, 128 and unbounded; `all` over 96 Effects delayed 3 ms at 1, 8, 9, 16 and unbounded; bounded `forEach` with `discard: true` | Collections |
| `concurrencyBench.bxs` | 128 child joins checked again with `joinSync()` after parent Scope closure, then 1, 8, 64 and 256 delayed branches under unbounded `all`, with elapsed time checked against the delay | Fibers, executor |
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

The interruption and stalled mapping probes use the internal
`fiber.terminationFuture().get( 30000 )` to bound the wait and include cleanup.
The stalled merge probe uses `awaitSync()` for a normal drain. It also waits
through finalization after cancellation, with no built-in timeout.

## Race completion comparison

From a prepared checkout, run the following commands with Python 3.9+, local
Git history and a standalone BoxLang 1.20.1 JAR. Repeat the Java command in
three fresh JVMs and retain the output, including raw nanosecond deltas.

```bash
python benchmarks/prepareRace.py
java -jar /path/to/boxlang-1.20.1.jar --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/raceBench.bxs
```

`prepareRace.py` reads the scanning interpreter from commit `c57bd02`, which
already uses immediate Fiber interruption. It stages a renamed class under
ignored `benchmarks/build/` and updates the internal Scope type. Use it only
for this benchmark. Both interpreters use the checkout's Effect, Fiber,
Cause, Scope implementation and executor. This compares two interpreter
revisions on the same race, so differences can include other dispatch costs.

`raceBench.bxs` prebuilds one first-success race of 128 immediate Effects
per scenario. Only input 1 succeeds, only input 128 succeeds, or every
input fails. The driver then repeats the input 1 case in the same JVM. Position is input order, independent of notification order.
Within one JVM the interpreters alternate which runs first. Each gets three
warmups and five timed `runSyncExit` calls per scenario, including admission
and loser shutdown. Construction and correctness checks are outside the
`System.nanoTime()` interval. The driver checks the winner or the ordered
failure values after every call and rejects profiling or mismatched executors.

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

### Recorded samples

The original three matched sessions used `io-tasks` for both sides. The
table shows per-JVM medians in milliseconds, in run order. The original
driver checked the failure count. Its temporary scan source was unavailable
for verification, so the reproducible driver above pins a local Git revision
and checks every failure value.

| Successful input | Scan | Queue |
| --- | --- | --- |
| 1 | 210.16, 108.68, 155.38 | 159.76, 197.74, 153.56 |
| 128 | 206.80, 244.64, 234.46 | 120.56, 82.89, 113.56 |
| None | 177.93, 256.51, 205.24 | 156.80, 130.89, 161.39 |

The last-position and all-failed scenarios favored the queue in every pair.
The first-position result varied from a gain to a substantial slowdown.
There is little scanning to avoid when the first available success wins
immediately, and callbacks still cost work for every contender. These
samples support removing repeated scans. They do not establish a general
speedup or a timing threshold.

### Warmup check with the pinned scan

On Windows with an i9-11900K, Temurin 25.0.5.1, BoxLang 1.20.1+69,
`io-tasks` and coverage off, a second set of three JVMs showed a
10–18% slowdown for input 1 (scan 69.96, 59.95, 55.56 ms and queue 82.51,
66.15, 62.25 ms). To check whether scenario order mattered, the driver
repeated input 1 at the end of three more JVMs. These are the per-JVM
medians in milliseconds with the Scope and Fiber changes integrated.
Other local verification was running on the host, so compare matched
pairs and treat the absolute rates as indicative.

| Successful input | Scan | Queue |
| --- | --- | --- |
| 1 | 97.72, 84.75, 53.04 | 83.92, 71.58, 57.86 |
| 128 | 77.46, 82.29, 72.92 | 51.42, 52.08, 48.39 |
| None | 78.94, 87.05, 92.73 | 62.62, 61.84, 65.28 |
| 1 again | 39.32, 45.86, 39.95 | 38.95, 44.25, 39.63 |

The repeated early-winner medians were within 4% of one another in each
pair. The first scenario is sensitive to warmup and host load. Keeping one
queue for all races accepts the possibility of higher startup cost for an
early winner in exchange for bounded notification work per contender and
consistent rejection handling.

## Application comparison

Use a quiet machine, Git, Python 3.9+ (standard library only), a Java 21+
HotSpot JDK and a standalone BoxLang CLI JAR. Run from the repository root.
The candidate defaults to the committed `HEAD`. Pass a commit or branch to
`--candidate` to select another revision. Uncommitted module edits are excluded.

```bash
python benchmarks/compare.py /path/to/boxlang-1.20.1.jar
python benchmarks/compare.py /path/to/boxlang-1.20.1.jar --candidate b8f9ded --pairs 3
```

The second command measures host variation with the same 2.0 code on both
sides. Both commands require the 2.0 commit
`b8f9ded3404ca132b2c170b6c98bedba07e33aa4` in local Git history.
`compare.py` extracts only `models/`, `ModuleConfig.bx` and `box.json` with
`git archive` into separate module directories in the printed, ignored
`.boxlang/bench-*/` folder. It copies the same local `applicationBench.bxs`
and `BenchmarkSupport.bx` to each side and disables coverage. Each JVM has a
new home and class cache. The default three pairs alternate which side goes
first (AB, BA, AB). Increase `--pairs` to repeat a noisy comparison.

The runner verifies the loaded module paths, Java and BoxLang versions,
resolved executor and work counts. Every JVM has a 180-second timeout.
Check the numbered logs on failure. Each successful JVM saves its own JSON
with raw batch `ns` and `bytes` plus operation and correctness counts. Keep
these files, the host details, the scripts and `summary.json` with any
performance conclusion. For a single checkout smoke run including local edits,
use the prepared test home described [below](#running).

```bash
java -jar /path/to/boxlang-1.20.1.jar --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/applicationBench.bxs
```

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

The console shows median nanoseconds per operation for both sides and
candidate operations per second. Each side uses the median of its per-JVM
medians. The summary also gives throughput for both sides and pooled p50
and p90 of the five batch averages per JVM. These describe variation across
batches. Individual request latency can vary within a batch.

The change columns use the median percentage change across matched JVM
pairs. A positive change means
more time or more allocated bytes per operation. `REVIEW` marks an increase
above 10% in at least three pairs with a median paired increase above 10%.
`REPEAT` marks less consistent increases over 10%. Repeat on an idle host,
check native controls, investigate repeatable regressions and record the
evidence for accepting any trade-off. Timing flags never change the exit
code. Failed correctness checks invalidate the comparison.

### 2.0 and 3.0 application samples

On Windows 11 (i9-11900K, Temurin 25.0.5.1, BoxLang 1.20.1+69, `io-tasks`,
coverage off), `compare.py` compared 2.0 (`b8f9ded`) with 3.0 (`0ca2d2b`)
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

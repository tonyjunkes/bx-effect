# Benchmarks

The benchmark scripts are correctness-checked local comparison tools, not CI
timing gates. Each scenario performs one warmup followed by five measured
samples and reports minimum and median elapsed milliseconds using
`java.lang.System.nanoTime()`.

Async and concurrency scenarios also require elapsed time to reach the requested
delay (with 1 ms rounding tolerance). Results from before the live Clock fix are
not valid delay baselines. Use an isolated `BOXLANG_HOME` when an installed copy
of bx-effect would otherwise shadow the checkout's module imports.

Run them from the repository root with the isolated checkout configuration, for
example:

```bash
box boxlang cli --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/EffectRuntimeBench.bxm
```

For a performance change, run the affected benchmark three times before and
after the change on the same machine and runtime. Retain a change when the
median improves consistently by roughly ten percent, or when it removes a
demonstrable allocation or complexity problem without materially regressing
other scenarios. Record the BoxLang version, Java version, executor override,
and machine context with any published result.

Capture a prebuilt kernel graph with Java Flight Recorder after its warmup:

```bash
box boxlang cli --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/EffectRuntimeProfile.bxm --mode=map
box boxlang cli --bx-home .boxlang/test --bx-config tests/boxlang.json benchmarks/EffectRuntimeProfile.bxm --mode=flatMap
```

The recordings are written under the ignored `benchmarks/build/` directory by
default. Use `jfr view hot-methods` and `jfr view allocation-by-class` to inspect
them.

The scripts cover:

- 100,000-node `map` and `flatMap` interpretation;
- Java Flight Recorder profiles for prebuilt `map` and `flatMap` graphs through
  `EffectRuntimeProfile.bxm`;
- delayed async execution and concurrency scaling;
- nested Layer reuse and sibling Layer builds;
- repeated `ManagedRuntime` boundaries with one application Layer build and release;
- 100,000-value Stream mapping, 10,000 repeated pulls, Queue consumption,
  early interruption, and an indicative retained-memory reading;
- Context lookup/provision and Scope finalization.

`CollectionBench.bxm` measures balanced and skewed Cause traversal, repeated
Stream concatenation construction, and bounded `forEach(discard:true)`. Run it
with the same isolated-home/config flags above. Capture before/after samples
for local comparison; these are evidence for that workload, not performance promises.

`CollectionRuntimeBench.bxm` compares a 10,000-value native loop with sequential
`forEach`, and measures 1,000 immediate Effects at concurrency 1, 8, 9, 16, 32, 128,
and unbounded. It first warms 10,000 native children independently of `forEach`
so the inline and Fiber-based variants prepare the child runtime equally.
Immediate Effects isolate runtime/completion bookkeeping from
I/O latency; a second workload runs 96 delayed Effects at 1, 8, 9, 16 and
unbounded concurrency. `ConcurrencyBench.bxm` checks additional delayed work. StreamBench
also asserts that a 100,000-value `mapEffect(...).take(1)` calls its mapper once.

`ConcurrentStreamBench.bxm` compares sequential mapping, a grouped/bounded
`forEach` workaround, and ordered/unordered concurrent mapping over the same
skewed delayed workload. It checks values and the applicable ordering contract.
These timings describe that workload, not arbitrary HTTP latency or payload size.

`NativeStreamBench.bxm` compares native file reads through sequential, grouped,
ordered and unordered mapping. It also holds the first ordered item while the
window fills with 64 KiB payloads, checks admission, resumes all 2,048 reads,
and reports heap usage before the stall, during it and after draining. Run three
fresh JVMs. Full-GC requests make these indicative retained-heap observations;
they are not allocation profiles or byte-size guarantees for arbitrary sources.

The repeated, seeded `tests.specs.stress` suite covers acquisition/cancellation,
Layer contention, failed releases, shuffled completions and simultaneous bounded
Queue/PubSub shutdown. It runs in the full suite; use the normal runner with
`--directory=tests.specs.stress` to repeat it independently.

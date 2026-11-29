# BX Effect

Build workflows with consistent error handling, retries, concurrency, and resource cleanup.

BX Effect is a BoxLang module for combining operations such as HTTP requests,
database queries, and file processing into reusable programs. Define the work,
choose how failures should be handled, and run it synchronously or asynchronously.

Use it when a workflow needs more than a single function call: retry a failed
request, process a batch with a concurrency limit, supply services for testing,
or release resources when work finishes or is interrupted. You can introduce it
around one operation and build from there.

Inspired by [Effect](https://effect.website/), BX Effect provides its own API for
BoxLang applications. Since 2.0 the names it shares with Effect 4 mean the same
thing. If you know Effect, start with [Coming from Effect](docs/coming-from-effect.md);
if you are upgrading from 1.x, follow the [migration guide](docs/migrating-to-2.0.md).

## Requirements

- BoxLang 1.18.0+
- Java 21+

## Supported Features

| Capability | What you can do |
| --- | --- |
| Workflow composition | Transform results with `map`, chain operations with `flatMap`, and observe values with `tap`. |
| Error handling | Map synchronous or native future failures to expected errors while keeping defects and interruption distinguishable. Recover the first expected failure with `catchAll`, `result()`, or `catchDefect`, and inspect complete outcomes with `Exit` and `Cause` (`reasons()` lists leaves and marks cleanup failures). |
| Retries and timing | Retry failed operations, cap backoff waits with `Schedule.maxDelay`, repeat successful ones, set timeouts (`timeout`, `timeoutOption`), bound total retry time with `upTo`, and align a wait to a cron time with `Schedule::cron`. |
| Concurrency | Run batches with a concurrency limit, race operations for the first success (`race`) or first completion (`raceFirst`), fall back sequentially with `firstSuccessOf`, and manage running work through Fibers, including `forkIn` and `forkDetach`. Integrate existing `BoxFuture` APIs. |
| Resource cleanup | Pair acquisition with release and use `Effect::scoped` for local lifetimes that finish children and cleanup before following work. |
| Dependency management | Supply services through `Context` and `Layer`, and reuse services across runs with `ManagedRuntime`. Each `provide` shares enclosing builds and releases its own at exit. |
| Coordination | Signal completion with `Deferred`, limit access with `Semaphore`, share atomic state with `Ref` and `SynchronizedRef`, buffer work with `Queue`, broadcast through `PubSub`, and track workers started over time with `FiberSet`. |
| Streams | Transform and consume sequences on demand, with explicit bounded concurrent mapping, `merge` and `mergeAll` for fan-in, Queue/PubSub sources, and cleanup when consumption ends. |
| Testing and diagnostics | Control time with `TestClock` and observe runtime events with an optional observer or logging adapter. |

## Installation

> You can refer to the [official BoxLang modules docs](https://boxlang.ortusbooks.com/getting-started/installation/modules) for which runtime option may best suit your needs.

### BoxLang CLI

```bash
install-bx-module bx-effect
```

### CommandBox CLI

```bash
box install bx-effect
```

## Usage

### Example workflow

```boxlang
import models.effect.Effect@bxeffect;

program = Effect::sync( () => jsonDeserialize( '{"name":"Sam"}' ) )
	.map( user => "Hello, " & user.name & "!" );

println( Effect::runSync( program ) ); // Hello, Sam!
```

An **Effect** describes an operation and how to handle its result. `sync` wraps
a function, `map` transforms its success value, and `runSync` executes the
program. The supplied functions run when you execute the program; building the
chain does not call them.

Use `flatMap` when the next step returns another Effect, and `tap` when you want
to run an Effect without replacing the current success value.

### Handle expected errors

Use `Effect::try()` to turn exceptions from an operation into errors your
application can handle. This complete example falls back to a guest user when
JSON parsing fails:

```boxlang
import models.effect.Effect@bxeffect;

program = Effect::try(
		try: () => jsonDeserialize( "invalid JSON" ),
		catch: error => { _tag: "InvalidUserData", message: error.message }
	)
	.catchTag( "InvalidUserData", error => Effect::succeed( { name: "Guest" } ) )
	.map( user => user.name );

println( Effect::runSync( program ) ); // Guest
```

The `_tag` field identifies an error for `catchTag`. Use `Effect::fail()` to
report an expected error directly, or `catchAll` to recover from the first
expected error. Exceptions thrown by `sync`, transformations, or handlers are
**defects**; `catchAll` and `catchTag` do not recover a failure that holds one,
or a failure retained from failed cleanup. `catchCause` explicitly handles the
complete failure, including defects and interruption.

Add `.retry( Schedule::recurs( 3 ) )` before recovery to allow up to three retries
after the initial attempt, importing `models.effect.Schedule@bxeffect` first.
Retry applies to expected errors only. The [schedules guide](docs/schedules.md)
covers delays, backoff, repeat, and timeout policies.

For asynchronous operations, `Effect::tryBoxFuture(try: factory, catch: mapper)`
maps native future rejection and ordinary factory exceptions to expected errors.
Cancellation remains interruption. See the [HTTP recipe](docs/native-integrations.md#http)
for a native client example.

### Process a batch concurrently

`forEach` creates an Effect for each input and limits how many run at once.
This example normalizes names and returns the results in input order:

```boxlang
import models.effect.Effect@bxeffect;

program = Effect::forEach(
	[ "sam", "alex", "jordan" ],
	( name, index ) => Effect::sync( () => uCase( name ) ),
	{ concurrency: 2 }
);

future = Effect::runFuture( program );
println( arrayToList( future.get() ) ); // SAM,ALEX,JORDAN
```

`runFuture` returns a `BoxFuture` without waiting for the program to finish;
`get()` waits for its result. Replace the per-item operation with your own
Effect to process files, make requests, or save records.

`all` and `forEach` run one item at a time and fail fast by default. Set
`concurrency` to run branches in parallel, and `mode: "accumulate"` to wait for
all branches and retain their failures in input order. See the
[concurrency guide](docs/concurrency.md) for cancellation and coordination.

### Choose how to run a program

| Method | Result |
| --- | --- |
| `Effect::runSync( program )` | The success value, or a thrown `bxeffect.EffectFailureException`. |
| `Effect::runSyncExit( program )` | An `Exit` containing the success value or complete failure `Cause`. |
| `Effect::runFuture( program )` | A `BoxFuture` that completes with the success value or exceptionally on failure. |
| `Effect::runFutureExit( program )` | A `BoxFuture` that completes with an `Exit`. |
| `Effect::runFork( program )` | A `Fiber` you can poll, join, or request to interrupt. |

Choose an `Exit` method when you want to inspect failure as a value instead of
catching an exception. Fiber interruption is best effort; scoped cleanup still
runs. For services shared across repeated runs, use
[`ManagedRuntime`](docs/managed-runtime.md) and close it when their lifetime ends.

## Guides

For AI-assisted application development, copy [SKILL.md](SKILL.md) into your
agent's skills directory as `bx-effect/SKILL.md`. It covers public API usage,
failure channels, and resource ownership without requiring this repository.

Start with [Getting started](docs/getting-started.md), which also covers
[adopting incrementally](docs/getting-started.md#adopting-incrementally), then
choose a guide for the next concern in your application:

| Guide | Learn how to… |
| --- | --- |
| [Error handling and outcomes](docs/error-model.md) | Distinguish expected errors, defects, and interruption; recover with the typed rule; work with `Exit`, `Cause`, and `Attempt`. |
| [Resources and cleanup](docs/resources.md) | Acquire resources, register release actions, and handle cleanup failures. |
| [Services and Layers](docs/services-and-layers.md) | Declare dependencies, provide implementations, and compose service setup. |
| [ManagedRuntime](docs/managed-runtime.md) | Reuse application services across runs and shut them down safely. |
| [Concurrency and coordination](docs/concurrency.md) | Use BoxFutures, Fibers, racing, Deferred, Semaphore, Ref, FiberSet, Queue, and PubSub. |
| [Streams](docs/streams.md) | Build and consume sequences with demand-driven processing and resource cleanup. |
| [Schedules and timeouts](docs/schedules.md) | Configure retries, repeats, and timeouts, and test timing with `TestClock`. |
| [Runtime observability](docs/observability.md) | Observe runtime events and connect an existing logger. |
| [BoxLang integration recipes](docs/native-integrations.md) | Wrap HTTP, database, file, and asynchronous operations. |
| [Coming from Effect](docs/coming-from-effect.md) | Find the names shared with Effect 4, the intentional differences, and the BoxLang-native replacements. |
| [Migrating from 1.x to 2.0](docs/migrating-to-2.0.md) | Update typed recovery, racing, `all`, and Layer sharing code, with 1.x and 2.0 snippets. |
| [Public API and compatibility](docs/public-api.md) | Find the supported classes and methods for the 2.x API. |

## Contributing & Testing

Bug reports and pull requests are welcome through
[GitHub](https://github.com/tonyjunkes/bx-effect). Include a reproduction and your
BoxLang/Java versions. See [Contributing](CONTRIBUTING.md) for the supported
runtimes, dependency preparation, tests, and benchmarks. Production
applications require no TestBox or framework development dependencies.

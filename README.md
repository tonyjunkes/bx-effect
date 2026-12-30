# BX Effect

[![Latest published release](https://img.shields.io/github/v/release/tonyjunkes/bx-effect?style=flat-square&label=published)](https://github.com/tonyjunkes/bx-effect/releases)
[![MIT license](https://img.shields.io/github/license/tonyjunkes/bx-effect?style=flat-square)](https://github.com/tonyjunkes/bx-effect/blob/main/LICENSE)

BX Effect, inspired by [Effect](https://effect.website/), helps BoxLang applications handle failures, retries, and cleanup
across a series of operations.

Use ordinary BoxLang functions for local calculations. Reach for BX Effect
when several steps share a resource or need the same error handling. During
a file import, for example, BoxLang reads the file and sends HTTP requests.
BX Effect can limit concurrent requests and run your cleanup code even if
a request fails.

## Installation

This guide covers the **3.0 preview**, which is under active development.
For the published version, see the [release documentation][published].

The preview requires [BoxLang](https://boxlang.io/) **1.20.1 or later**
and **Java 21 or later**. From your project directory, install it with
[CommandBox](https://www.ortussolutions.com/products/commandbox).

```sh
box install "ID=tonyjunkes/bx-effect#bx-effect-3.0" directory=boxlang_modules
```

The package is `bx-effect`. Import it as `bxeffect`. Restart any running
BoxLang runtime that needs to load the module.

## Quick start

This example reads a name from JSON and falls back to `Guest` if the JSON
is malformed. Save it as `profile.bxs` and run `boxlang profile.bxs` from
your project directory.

```boxlang
import models.effect.Effect@bxeffect;

function readName( body ) {
	return Effect::try(
		try: () => jsonDeserialize( body ),
		catch: error => { _tag: "InvalidJSON" }
	)
		.map( profile => profile.name )
		.catchTag( "InvalidJSON", error => Effect::succeed( "Guest" ) );
}

println( Effect::runSync( readName( '{"name":"Ada"}' ) ) );
println( Effect::runSync( readName( "invalid" ) ) );
```

```text
Ada
Guest
```

An **Effect** describes work to run later. Calling `readName` builds that
description. `Effect::runSync` runs it and returns the value. On success,
`map` reads the name. If parsing throws, `Effect::try` labels the failure
`InvalidJSON`, and `catchTag` handles just that error.

## Process a batch without losing good rows

Save this second example as `import.bxs` and run `boxlang import.bxs`.
It processes at most two rows at a time. Each result stays in input order,
so you can report the original row number even if work finishes out of order.

```boxlang
import models.effect.Effect@bxeffect;

rows = [ '{"id":11}', 'invalid', '{"id":13}' ];
program = Effect::forEach(
	rows,
	( row, index ) => Effect::try(
		try: () => jsonDeserialize( row ),
		catch: error => { _tag: "InvalidRow", rowNumber: index }
	),
	{ concurrency: 2, mode: "result" }
);

for ( outcome in Effect::runSync( program ) ) {
	println( outcome.match(
		record => "Accepted " & record.id,
		failure => "Rejected row " & failure.rowNumber
	) );
}
```

```text
Accepted 11
Rejected row 2
Accepted 13
```

By default, `forEach` runs one item at a time and stops at the first
failure. Here, `mode: "result"` keeps expected errors alongside successful
values. A defect, interruption, or failed cleanup still fails the batch.

## Build a workflow

Use `flatMap` when the next Effect needs the previous result. Use `andThen`
to run another Effect after success without passing it that result. Use
`tap` to do something with the value, such as logging it, and keep it for
the next step.

Choose how to run the whole workflow in your request handler, command, or job.

| When you need to… | Use |
| --- | --- |
| Return a value or throw on failure | `Effect::runSync( program )` |
| Inspect success, failure, or interruption | `Effect::runSyncExit( program )` |
| Work with a native BoxFuture | `Effect::runFuture( program )` |
| Start work you can join or interrupt | `Effect::runFork( program )` |

## Guides and examples

Start with [your first workflow][start] or look up a method in the
[public API][api]. The [integration recipes][recipes] show how to use
BoxLang HTTP, JDBC transactions, files, validation, BoxCache, logging,
and scheduled tasks, plus WireBox and ColdBox.

| Task | Guide |
| --- | --- |
| Recover from expected failures and diagnose defects | [Errors and outcomes][errors] |
| Retry a request within a time limit | [Schedules and timeouts][time] |
| Limit parallel work or coordinate workers | [Concurrency][concurrency] |
| Release a resource when work stops early | [Resources][resources] |
| Swap a service for a test double | [Services and Layers][services] |
| Share services across requests | [ManagedRuntime][runtime] |
| Process a large file in batches | [Streams][streams] |
| Trace waits and log metadata | [Observability][observability] |

Upgrading from 2.x? See the [3.0 migration notes][migration]. For coding
agents, copy [SKILL.md][skill] to `bx-effect/SKILL.md` in your agent's
skills directory.

## Development

See [Contributing][contributing] to report a bug, run the tests, or propose a change.

## License

[MIT](https://github.com/tonyjunkes/bx-effect/blob/main/LICENSE)

[published]: https://github.com/tonyjunkes/bx-effect/blob/main/README.md
[start]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/getting-started.md
[api]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/public-api.md
[recipes]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/native-integrations.md
[errors]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/error-model.md
[time]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/schedules.md
[concurrency]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/concurrency.md
[resources]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/resources.md
[services]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/services-and-layers.md
[runtime]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/managed-runtime.md
[streams]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/streams.md
[observability]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/observability.md
[migration]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/docs/migrating-to-3.0.md
[skill]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/SKILL.md
[contributing]: https://github.com/tonyjunkes/bx-effect/blob/bx-effect-3.0/CONTRIBUTING.md

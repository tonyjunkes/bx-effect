# BX Effect

Process a batch of records, keep the good rows and report exactly which ones failed.
BoxLang parses the JSON. BX Effect limits the work to two rows at a time and
returns a result for each row in input order.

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

outcomes = Effect::runSync( program );
for ( outcome in outcomes ) {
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

`Effect::try` turns a parser exception into an expected error. In `"result"`
mode that error stays in the second row. A defect, interruption or failed
cleanup still fails the batch. Without options, `forEach` runs sequentially
and stops at the first failure.

## Installation

Use **BoxLang 1.20.1+** and **Java 21+**. Install with the BoxLang CLI
or run `box install bx-effect` in CommandBox.

```sh
install-bx-module bx-effect
```

Restart a running BoxLang runtime so it loads the module as `bxeffect`.
Save the example above as `import.bxs` and run `boxlang import.bxs`.
Each BoxLang example on this page runs as a separate script.

## Describe a workflow once

An Effect describes work. Build the chain first, then run it at the edge of
your command, request or job. Here a malformed profile selects a fallback before
the greeting is formatted.

```boxlang
import models.effect.Effect@bxeffect;

greeting = Effect::try(
	try: () => jsonDeserialize( "invalid" ),
	catch: error => { _tag: "InvalidProfile" }
)
	.catchTag( "InvalidProfile", error => Effect::succeed( { name: "Guest" } ) )
	.map( profile => "Hello, " & profile.name );

println( Effect::runSync( greeting ) );
```

```text
Hello, Guest
```

Use `map` for a BoxLang function, `flatMap` to choose the next Effect from
the result, `andThen` for an independent next step and `tap` to run an
Effect while keeping the value. Choose `runSyncExit` to inspect the full
outcome, `runFuture` to return a native BoxFuture or `runFork` to manage a
running Fiber.

## Guides

Start with [your first workflow](docs/getting-started.md). Keep ordinary
functions for local calculations and use BX Effect where steps share a
failure policy, a concurrency limit or a resource lifetime.

| I want to… | Guide |
| --- | --- |
| Recover a rejected row and diagnose unexpected failures | [Errors and outcomes](docs/error-model.md) |
| Retry a read within a budget or test a timeout | [Schedules and time](docs/schedules.md) |
| Run named tasks, join workers or coordinate producers | [Concurrency](docs/concurrency.md) |
| Close a file even when processing stops early | [Resources](docs/resources.md) |
| Supply a test client or build dependent services | [Services and Layers](docs/services-and-layers.md) |
| Share services across requests and shut down workers | [ManagedRuntime](docs/managed-runtime.md) |
| Process large inputs and flush live batches by size or time | [Streams](docs/streams.md) |
| Trace waits and send metadata to a logger | [Observability](docs/observability.md) |

## Integrations and reference

The [integration recipes](docs/native-integrations.md) cover native HTTP,
JDBC transactions, files, validation, BoxCache, logging and scheduled tasks,
plus explicit WireBox and ColdBox lifecycle hooks.

See the [public API](docs/public-api.md) for supported imports, methods and
defaults. For agent-assisted application development, copy [SKILL.md](SKILL.md)
to `bx-effect/SKILL.md` in your agent's skills directory.

BX Effect takes inspiration from [Effect](https://effect.website/).
See [Contributing](https://github.com/tonyjunkes/bx-effect/blob/main/CONTRIBUTING.md)
to report a bug or contribute a change.

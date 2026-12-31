# Contributing

BX Effect supports BoxLang 1.20.1 and later with Java 21+. Development uses
TestBox 7.3.1 and pinned Derby and ColdBox dependencies. See [box.json](box.json)
for their versions.
These development dependencies are excluded from the production package.

## Prepare and test

Run from the repository root with the selected BoxLang runtime:

```bash
box install
box run-script test:prepare
box run-script test
```

For a standalone BoxLang installation, preparation and tests are:

```bash
boxlang --bx-home .boxlang/compiler --bx-config tests/boxlang.compiler.json tests/PrepareFrameworks.bx
boxlang --bx-home .boxlang/test --bx-config tests/boxlang.json testbox/system/runners/BoxLangRunner.bx --directory=tests.specs --stream --write-report=false --properties-summary=false --stacktrace=short
```

`test:prepare` first links `.boxlang/modules/bxeffect` to the checkout, a
junction on Windows and a symbolic link elsewhere. The test configs load the
module only from that link, so a neighboring folder, such as another worktree
or project, is never loaded in its place. It then rebuilds the pinned
ColdBox/cbproxies sources using the selected runtime's native compiler. Their published package contains snapshot-generated
bytecode that stable runtimes may not load. Source checksums, compilation results,
and checkout-local targets are verified before the installed development copy
is replaced. Original dependencies and build output remain under
`.boxlang/framework-build`. Run preparation in every new checkout or worktree,
after installing dependencies, and after switching runtime bytecode versions. The compiler home has no framework modules
or CFML compatibility enabled. Applications installing BX Effect need none of
this preparation.

Always retain the isolated `--bx-home .boxlang/test` for checkout specs and
benchmarks. It prevents a globally installed module from shadowing the checkout.
Focused iteration replaces `tests.specs` with a package such as
`tests.specs.async` or `tests.specs.stream`; `--bundles=tests.specs.stream.ConcurrentMapSpec`
selects one bundle. The directory option accepts one package, not a comma list.

Require positive passes, zero failures and zero errors. Check that every intended
bundle ran and only the ColdBox HTTP suite was skipped. The process exit code
alone is insufficient. CI writes JSON and validates totals. For local JSON
reports, use `--write-report=true --write-json-report=true` and an **absolute**
`--reportpath`; relative paths can resolve under TestBox's own templates.

Run the executor override after runtime/module configuration changes:

```bash
boxlang --bx-home .boxlang/test --bx-config tests/boxlang.executor-override.json testbox/system/runners/BoxLangRunner.bx --directory=tests.specs.module --stream --write-report=false --properties-summary=false --stacktrace=short
```

## Coverage

After preparation, run the ordinary and profiled CLI suites together.

```bash
box run-script coverage
```

The equivalent standalone command is

```bash
boxlang --bx-home .boxlang/coverage --bx-config tests/boxlang.coverage.json tests/Coverage.bx
```

The runner starts a separate ordinary TestBox process using the same runtime
and JVM. Its JSON report goes to `.boxlang/ordinary-results`. To focus both
runs, append a package such as `--directory=tests.specs.module` to the standalone
command. A focused run replaces the reports, so run the complete suite before
reporting project coverage.

Instrumentation uses a separate home and `.boxlang/coverage-classes`. Keep
profiling off for ordinary tests and benchmarks. The runner checks discovery
against the spec files, compares suite and spec names, outcomes and skips,
and verifies that every class under `models/effect` was captured through the
checkout link. Compilation errors, missing reports or zero hits in `Effect`
or `EffectRuntime` fail the run. Module activation happens before capture
and is checked separately by the module specs and installed consumer.

BoxLang can record module imports under the checkout link and instance
methods under the link's target. [ModuleCoverage](tests/resources/ModuleCoverage.bx)
adds the hit counts for those two paths before TestBox generates reports.
Each executable line still counts once. If instance methods appear uncovered
despite passing specs, check both paths in the profiler.

Open `tests/results/coverage/html/index.html` for line details. The same
directory tree contains `lcov.info`, `cobertura.xml` and `summary.md` with
missed lines by file. Coverage has no percentage threshold.

## Framework and consumer checks

With a matching BoxLang MiniServer on PATH:

```bash
box run-script test:frameworks
```

The native equivalent is:

```bash
boxlang --bx-home .boxlang/framework-runner --bx-config tests/boxlang.json tests/RunFrameworks.bx
```

The runner starts a loopback server, checks HTTP responses, reinitialization and
application shutdown, then stops the process tree. On failure it prints each
failing spec with a shortened message; the full report and server log are under
`.boxlang/framework-integration`. Set `MINISERVER_JAR` to a matching
MiniServer JAR when the launcher is unavailable, or `BX_EFFECT_FRAMEWORK_PORT`
to override port 8951. The normal CLI suite skips HTTP-only cases. The CLI and
HTTP suites share `tests/boxlang.json`, which keeps CFML compatibility disabled.

Run the production install check in a clean checkout **before** installing
development dependencies or creating the checkout link.

```bash
boxlang --bx-home .boxlang/compiler --bx-config tests/boxlang.compiler.json tests/consumer/check.bxs
```

The BoxLang script uses CommandBox to install into a temporary directory
containing spaces. It verifies the public file list and executes each
installed README example in its own CLI process, checking both output and
the loaded module path. The ordinary suite covers individual operators.

Pull requests to `main`, `develop` and `bx-effect-3.0` and releases from `main`
share [Linux and Windows verification](.github/workflows). Linux tests the
minimum, latest stable and snapshot runtimes. Every leg prepares frameworks
and runs the ordinary suite. Latest stable also checks the executor override,
production install, release automation and ColdBox HTTP.
It supplies the ordinary JSON report to the coverage command via `--baseline`,
adds the missed lines to the job summary and uploads the reports on success.
Windows checks the production install and HTTP startup and
shutdown on 1.20.1. Release publishing requires both workflows to pass and
a `## <version>` heading in `CHANGELOG.md`. Run
`bash tests/ci/release-workflow-test.sh` to exercise the workflow guards locally.

The full suite includes a repeated, seeded stress package covering acquisition
and cancellation, Layer contention, failed releases, shuffled completions and
simultaneous bounded Queue/PubSub shutdown. Repeat it on its own with the normal
runner and `--directory=tests.specs.stress`.

## Documentation snippets

The default suite checks documentation examples. `tests/specs/docs/DocSnippetSpec.bx`
reads every fenced `boxlang`, `bx`, `bxs` and `cfscript` block (including fences
with info-string attributes such as `boxlang title=...`) in `docs/*.md`,
`README.md` and `SKILL.md`, and parses each one with BoxLang's
`ortus.boxlang.compiler.parser.Parser`. A block fails the check if it does not parse, uses a `->`
lambda, or indents with spaces. Write doc closures with `=>`, because lambdas
cannot see outer variables, outer arguments or user-defined functions. Keep
fragments with placeholders such as `userId` in the guides or usage skill.
Every README `boxlang` fence must run by itself and be followed immediately
by a `text` fence containing its exact console output. The
spec also runs the checker against `tests/resources/docs/seeded-snippets.md` to
prove it reports each failure and ignores arrows in strings, comments and other
fence languages. Keep that fixture outside `docs/`.

## Source conventions

`tests/specs/conventions/SourceConventionsSpec.bx`, part of the default suite,
checks every `.bx`, `.bxs` and `.bxm` file under `models/`, `tests/`, `examples/`
and the top level of `benchmarks/`, plus root classes:

- tabs for indentation, apart from ` * ` comment continuations, and LF line endings;
- `finally` blocks expanded over several lines;
- lower camelCase script and template names, PascalCase class names;
- no `.bxm` template that is a single `<bx:script>` block (use `.bxs`);
- no `bxeffect` exception types thrown from `examples/`;
- under `models/`, a class calls its own static functions as `static.name()`. Inside
  a static function BoxLang looks up a bare name in the calling class first, so an
  application's own `fail()` would run instead;
- under `models/`, no `init()` on a held import. See
  [class lookups](benchmarks/README.md#class-lookups).

Each failure names the file and line. The spec also feeds seeded samples through
every rule to prove each one reports.

## Changes and evidence

Trace behavior through callers, the [public inventory](docs/public-api.md), and
the relevant guide/spec. Preserve distinct tests for different failure channels,
ownership boundaries, or cancellation handoffs. Replace assumed race ordering
with bounded rendezvous. A small synthetic test can protect a real guarantee;
extra assertions that repeat another test need no separate case.

For performance work, follow [benchmark instructions](benchmarks/README.md).
Compare repeated samples on the same runtime and machine. Cleanup must preserve
required behavior and near-identical or better performance/efficiency; fewer
lines alone are insufficient evidence. Record actual workload limits and
measurement variation.

Update the inventory, guides and executable examples with public API changes.
Use semantic versioning, with migration notes for actual breaking changes.
Keep `box.json`, `ModuleConfig.bx` and `CHANGELOG.md` aligned, and inspect package
metadata with `box package show`. Main merges run automatic release verification
and publishing; prepare release metadata intentionally.

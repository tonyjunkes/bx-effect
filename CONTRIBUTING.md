# Contributing

BX Effect supports BoxLang 1.18.0 and later with Java 21+. The development
baseline is BoxLang 1.20.0. Development uses stable TestBox and pinned
Derby/ColdBox dependencies; see [box.json](box.json) for their versions.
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
module only from that link, so a neighbouring folder, such as another worktree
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

Require positive passes, zero failures, and zero errors. The process exit code
alone is insufficient. CI writes JSON and validates those totals. For local JSON
reports, use `--write-report=true --write-json-report=true` and an **absolute**
`--reportpath`; relative paths can resolve under TestBox's own templates.

Run the executor override after runtime/module configuration changes:

```bash
boxlang --bx-home .boxlang/test --bx-config tests/boxlang.executor-override.json testbox/system/runners/BoxLangRunner.bx --directory=tests.specs.module --stream --write-report=false --properties-summary=false --stacktrace=short
```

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

PR and release workflows share the reusable `verify.yml` and `windows.yml`
workflows. Linux CI covers minimum/latest/snapshot runtimes; every leg prepares
the framework dependencies first and also runs the executor override. Its latest
leg also runs `box package show` and installs a staged production package into
an isolated consumer, so packaging problems surface on pull requests. A Windows
stable-runtime lane checks module activation, real framework startup/shutdown,
and an installed consumer in a path containing spaces; release publishing waits
for it. Releases also require a `## <version>` heading in `CHANGELOG.md`, and
`tests/ci/release-workflow-test.sh` asserts the workflow structure. See
[the workflows](.github/workflows) and [consumer fixture](tests/consumer/smoke.bxs).

The full suite includes a repeated, seeded stress package covering acquisition
and cancellation, Layer contention, failed releases, shuffled completions and
simultaneous bounded Queue/PubSub shutdown. Repeat it on its own with the normal
runner and `--directory=tests.specs.stress`.

## Documentation snippets

The default suite checks documentation examples. `tests/specs/docs/DocSnippetSpec.bx`
reads every fenced `boxlang`, `bx`, `bxs` and `cfscript` block (including fences
with info-string attributes such as `boxlang title=...`) in `docs/*.md`,
`README.md` and `SKILL.md`, and parses each one with BoxLang's `ortus.boxlang.compiler.parser.Parser`, which is
available from 1.18.0. A block fails the check if it does not parse, uses a `->`
lambda, or indents with spaces. Write doc closures with `=>`, because lambdas
cannot see outer variables, outer arguments or user-defined functions. Snippets
are parsed but not executed, so placeholders such as `userId` are allowed. The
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
- no `bxeffect` exception types thrown from `examples/`.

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

# Coding standards

Review rules for BX Effect changes. The invariants and BoxLang conventions in
[AGENTS.md](AGENTS.md) are the contract; the mechanical conventions are enforced
by `tests/specs/conventions/SourceConventionsSpec.bx` and `tests/specs/docs/DocSnippetSpec.bx`,
so a review spends its attention on the judgement calls below.

## Behaviour

- Trace changed behaviour through callers and the relevant subsystem guide and spec.
  Check whether the tests miss a failing path; passing tests alone do not establish correctness.
- For lifetime or concurrency changes, examine acquisition and cancellation handoffs,
  concurrent close or reinit, and finalization ordering against the AGENTS.md invariants.
  A finding describes the triggering sequence and the observable failure.

## Integration, packaging and workflows

- Follow the consumer path: module activation and imports, minimum-runtime APIs,
  platform-specific launcher branches, and automatic release behaviour.
- Check examples as executable code.

## User-facing documentation

- README, `docs/*.md` guides and `SKILL.md` are written for people and agents using
  the module. They link only to other user material and state the reason for a
  design choice inline. ADRs (`docs/adr/`), agent notes (`docs/agents/`), AGENTS.md
  and this file are contributor material.
- Guides describe current behaviour. Roadmap candidates, release history and
  version-by-version feature lists belong in the CHANGELOG or an issue.

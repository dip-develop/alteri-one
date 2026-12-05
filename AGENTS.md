# AGENTS.md: instructions for AI agents

AlteriOne is a local-first personal assistant: one Dart runtime with `chat`, `task` and `resident` modes, extensions, LLM providers, LSP and MCP. Single owner, no multi-user. Stack: Dart 3.14; Flutter 3.50.1 for the client; Dart workspace + Melos 8.

After this file, `docs/spec/index.md` is the source of truth: read it, then the `AGENTS.md` of the directory you touch, then only the files the index names. Local files add rules; they do not override this file. Keep spec detail in the spec, not here.

## Invariants

1. `runtime/core` imports no Flutter, clients, CLI, bin or extensions (`tools/arch_check`).
2. Extensions use serializable contracts and the host API only; no core objects.
3. Only `PolicyGate` decides whether a tool runs (`docs/spec/domain.md`). The model cannot bypass it, request permission or choose an external server.
4. External content is untrusted. Taint applies to the run and to memory; only the owner clears a label.
5. Journal before every side effect; run state is a projection of the journal (`docs/spec/storage.md`).
6. `llama-server` built-ins stay disabled (`--tools`, `--agent`); `doctor` fails if `GET /tools` is non-empty.
7. `final`/`var` on parameters are allowed only in a primary-constructor header (Dart 3.14); nowhere else.
8. Config is YAML with a schemantic schema; secrets only from `${env:NAME}`.
9. Never edit generated files (`*.g.dart`); change the source and regenerate.
10. Public packages (`packages/`, `providers/`, `extensions/`) follow semver; pre-1.0 breaking changes bump the minor version and add a changelog entry. No multi-user mechanisms.
11. Do not use patterns in `docs/spec/forbidden-glossary.md`, even from old examples.
12. Documentation and code comments are English.

## Commands

`flutter pub get` is required first: `clients/app` is a Flutter member, so standalone Dart cannot resolve the workspace. Then `dart run melos run <script>` for `format`, `analyze`, `gen`, `arch`, `test`; `dart run melos run ci` runs format, analyze, arch and test; `dart run tools/docs_check/bin/docs_check.dart` checks links, anchors, forbidden terms and required AGENTS/CLAUDE files; `dart run tools/codegen_check/bin/codegen_check.dart` checks generated-code drift. Do not install Melos globally.

## Work

- Plan multi-file work and record steps in `docs/plan/<milestone>.md` (`_template.md`).
- Add tests for new behavior, including refusal, error and boundary paths. Never disable a lint or test to get green.
- Check pub.dev before adding a dependency; minimums are in `docs/spec/architecture.md`.
- A missing decision goes to `docs/spec/open-questions.md` or to the owner; `[VERIFY]` needs a spike and a test before implementation.
- Record decisions as ADRs (`docs/adr/0000-template.md`); accepted ADRs are not edited, only superseded. Work tracking is GitHub issues, not `TODO.md`.

## Ask the owner before

- changing a public API in `packages/`, or adding a dependency not in `docs/spec/architecture.md`;
- changing `PolicyGate`, taint labels, run capabilities or the host API;
- changing an accepted ADR or spec decision;
- deleting tests or goldens;
- merging a PR.

## Done

`dart run melos run ci`, `docs_check` and `codegen_check` green; tests cover new behavior and negative paths; spec updated where it describes the behavior and an ADR filed if a decision changed; plan steps checked and the issue closed after merge.

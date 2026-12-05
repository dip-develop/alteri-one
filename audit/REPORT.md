# AlteriOne documentation audit

- Repository: `dip-develop/alteri-one`, working tree `91f5d45`, clean.
- Specification audited: version 1.3 (`docs/spec/index.md`).
- Audit date: 2026-12-05.
- Scope: 136 Markdown files plus the YAML configuration examples and public Dart API entrypoints listed in section 2.

## 1. Summary

AlteriOne's documentation is structurally strong and internally cross-linked: every relative Markdown link resolves, the ADR and plan conventions are followed, the CI documentation check passes, and no secrets or reasoning traces were found. The central problem is staleness after rapid delivery: the root README and 13 package READMEs still describe M2, M3, or M4 as current while M0–M9 are marked Done, and several plan checkboxes assert work that the same plan calls deferred. The specification is the weakest area against the code: it documents a 24-hour approval timeout where the code uses 60 seconds, four memory HTTP routes and eight CLI command groups that do not exist, remote mode (M4b) in the MVP without an implementation or plan file, and a storage migration rule that is reversed in code.

The audit records 148 findings: 14 language and style, 11 document hygiene, 30 best-practice, 64 documentation-versus-implementation, and 29 plan-drift items. Three findings carry the highest operational risk: the approval timeout and `paused` transition mismatch (documented safety behavior does not exist), the shell-allowlist claim in a Done milestone (the allowlist is explicitly deferred), and the recommendation not to trust the documented remote-mode security controls because none are implemented. Thirty-one issues were opened, numbered #177–#207.

## 2. Environment and method

Commands were run from the repository root on 2026-12-05. The standalone `dart` on `PATH` is SDK 3.14.1. Because the workspace contains Flutter members, `dart pub get` at the root fails version solving; the repository's own CI uses `flutter pub get`, so the Flutter-bundled Dart 3.14.0 was used for the workspace commands.

| Check | Command | Result |
|---|---|---|
| SDK | `dart --version` | Dart 3.14.1 (standalone, no Flutter root) |
| Dependencies | `dart pub get` | Exit 1: `material_ui` requires the Flutter SDK |
| Dependencies (CI path) | `flutter pub get` | Exit 0 |
| Analyze | `flutter/bin/dart run melos run analyze` | Exit 0, 24 packages, `No issues found!` |
| Tests | `flutter/bin/dart run melos run test` | Exit 0, 1227 passed, 1 skipped, 21 packages, about 3 minutes |
| Full CI | `flutter/bin/dart run melos run ci --no-select` | Failed 2 of 3 runs: M7 LSP e2e timeout under concurrency 4 |
| Architecture | `flutter/bin/dart run melos run arch` | Exit 0, `arch_check: OK` |
| Format | `flutter/bin/dart run melos run format` | Exit 0, 338 files checked, 0 changed |
| Docs checker | `dart run tools/docs_check/bin/docs_check.dart` | Exit 0, `docs_check: OK` |
| Codegen checker | `flutter/bin/dart run tools/codegen_check/bin/codegen_check.dart` | Exit 0, `codegen_check: OK` |
| Arch checker | `dart run tools/arch_check/bin/arch_check.dart` | Exit 0, `arch_check: OK` |
| GitHub CLI | `gh auth status` | Authenticated as `Dimoshka`, `repo` and `workflow` scopes |

`codegen_check` and `melos` fail under the standalone SDK for the same Flutter version-solving reason; they pass under the CI interpreter. The single skipped test is deliberate: `providers/llama_cpp/test/conformance_real_test.dart:25` skips unless `ALTERIONE_LLAMA_URL` is set.

The full `melos run ci` is not reliably green. Two of three runs failed in `alteri_one_e2e` at `e2e/test/alteri_one_m7_e2e_test.dart:211`, where a run was still `queued` after the 5-second `_awaitFinished` deadline (`:697-705`). The same test passes in isolation and the whole `e2e` package passes when run alone; it fails only under `melos exec --concurrency 4` while real `dart language-server` subprocesses compete. This is a load-sensitive test defect, not a documentation defect, and it means CI can be red intermittently.

Not executed: real `llama-server`, a real `dart language-server`, Windows, and macOS. The metrics evidence comes from the working-tree `tools/metrics/report.json` (a JIT run), not from an AOT build. The report is recorded in `tools/metrics/report.md`; both files are gitignored generated artifacts.

Files read: every file under `docs/spec/` (21), `docs/adr/` (39), `docs/plan/` (12), and `docs/spikes/` (9); `docs/security/signing.md`; the root README, CONTRIBUTING, SECURITY, AGENTS and CLAUDE; all package, provider, and extension READMEs and CHANGELOGs; all subdirectory `AGENTS.md` and `CLAUDE.md` files; both distribution YAML files; `analysis_options.yaml`; the `.github` templates and `ci.yml`; `tools/metrics/README.md` and reports; and the public library entrypoints under `packages/`, `runtime/`, `providers/`, `extensions/` and `clients/`.

## 3. Assumptions

- The code is the record of what runs; the specification and ADRs are the record of what was intended. Where they disagree, the report records both and does not silently pick a winner.
- "M4b" is not implemented because no plan file, no TLS listener, no `public_hosts`, no pairing rate limit, and no remote-mode test exist.
- "Status: Done" on a plan file does not by itself prove a checked item; each checked claim was matched to a test or code path.
- Historical plan text that was true at the time (for example, M5's official build excluding LSP and MCP) is treated as plan drift when the file remains Done without a supersession note.
- The `tools/metrics/report.json` in the working tree is valid evidence even though it is gitignored.
- Reviewing with the Flutter-bundled Dart is equivalent to CI for the purposes of this audit; CI itself uses `flutter pub get` and Flutter's Dart.
- The brief's hypotheses about stale `TODO(m1)` and `TODO(M4)` markers are resolved: both markers were removed before this audit, and the remaining milestone TODOs (`TODO(m10)`, `TODO(m11)`) point at incomplete milestones.
- `docs/spec/index.md` version 1.3 is the canonical specification version.
- The audit did not edit the specification, ADRs, plans, or code; issue creation changed only GitHub state.
- The repository had no category labels, so `audit`, `plan-drift`, `doc-conflict`, `implementation-gap`, and `undocumented-behavior` were created.

## 4. Findings by dimension

### 4.1 Language and style

| ID | Location | Problem | Suggested fix |
|---|---|---|---|
| LANG-001 | `docs/spec/dart-language.md:1,19`; `docs/spec/contracts.md:114`; `docs/spec/extensions.md:7`; `docs/spec/index.md:33` | The specification mixes Dart 3.13 and 3.14. The project floor is 3.14 in `AGENTS.md`, all pubspecs and ADR-0014. | Retitle the file `# 7. Dart 3.14: language rules`, change the manifest example to `sdk: 3.14.0`, and replace "on Dart 3.13" with "on Dart 3.14". Tracked by #188. |
| LANG-002 | `docs/spec/extensions.md:91` | `AlterioneExtension` uses the binary spelling for a Dart type. | Use the SDK type name `AlteriOneExtension`; if the code uses the same misspelling, rename it in a separate code change. |
| LANG-003 | `docs/spec/deployment.md:124`, `docs/spec/open-questions.md:30,32,33,53,58,63`, `docs/spec/storage.md:19`, `docs/spec/contracts.md:106` | Cross-references alternate between "section 8.2", "§12.3", and "section 16.4 of `api.md`". | Standardize on "section N.M" and use a Markdown link on first mention. Replace `security.md §17.2` with "section 17.2". |
| LANG-004 | `docs/spec/integrations-lsp-mcp.md:83` | First person: "which bypasses our registry and policy". | Replace with "which bypasses the extension registry and policy". |
| LANG-005 | `docs/spec/open-questions.md:45,48-50,52,54,58-60,62-63`; `docs/spec/providers.md:120`; `docs/spec/storage.md:76` | Paths are written as bare prose, not links or backticks, so link checking skips them. | Convert each to an inline code path or a Markdown link; fix `schemantic_spike` to `schemantic_spike.md`. |
| LANG-006 | `docs/spec/api.md:1,5`; `docs/spec/storage.md:1,5` | Heading hierarchy jumps from H1 directly to H3; every other numbered file uses H2 for `N.M`. | Change `### 16.1` to `## 16.1` and `### 15.1` to `## 15.1`. |
| LANG-007 | `docs/spec/api.md:23`; `architecture.md:44`; `clients-cli.md:9`; `deployment.md:35`; `extensions.md:24`; `prompts-config.md:15,47,69` | Eight fenced blocks have no language tag. | Add `text` for trees and usage blocks, `handlebars` for the prompt template, and `dotenv` for `DART_VM_OPTIONS`. |
| LANG-008 | `docs/spec/index.md:21`; `docs/spec/architecture.md:7` | "Verified on the date of writing" gives no date, so staleness cannot be judged. | Replace with "Dependency versions verified on 2026-12-05" and update it when versions change. |
| LANG-009 | All 20 topic files, line 3 | The version banner is duplicated in 20 files and must be edited in each. | Keep the canonical version in `docs/spec/index.md` and replace the per-file banner with a one-line link to the index. |
| LANG-010 | `README.md:9` | "shipped as a native binary" reads as a released product; the same page says pre-alpha and release is M11. | Replace with "buildable as a native binary". |
| LANG-011 | `docs/spec/forbidden-glossary.md:43` | The rule singles out Russian when the policy is English-only. | Replace the row text with "Non-English documentation or comments" and keep "project policy" as the reason. |
| LANG-012 | `docs/spec/domain.md:136`; `prompts-config.md:123`; `task-mode.md:73` | The same wall-clock limit is called `maxDuration`, `max_seconds`, and `max_wall_time`. | Use `max_seconds` for the YAML key and `maxDuration` for the domain type; replace `max_wall_time` prose with "8 hours (`max_seconds: 28800`)". |
| LANG-013 | `docs/spec/extensions.md:34`; `integrations-lsp-mcp.md:14` | "several consecutive crashes" and "three consecutive crashes" describe the same kind of limit with different numbers. | State the actual limits: 5 for a generic extension, 3 for LSP and MCP. Tracked by #206. |
| LANG-014 | `docs/adr/0013-flutter-client-material-ui.md:21` | "M9 UI implementation" is the wrong milestone. | Replace "M9" with "M10". Tracked by #191. |

### 4.2 Document hygiene

| ID | Location | Problem | Suggested fix |
|---|---|---|---|
| HYG-001 | `architecture.md:16,28,155`; `domain.md:252`; `storage.md:24`; `dart-language.md:188`; `integrations-lsp-mcp.md:83,87`; `open-questions.md:12` | `[VERIFY]` markers remain for checks that `open-questions.md` records as closed (T7, T11, T12, T14, T16, T17, T20). | Delete the marker or change it to "verified (see Tn)"; keep markers only for genuinely open checks (T2, T5, T6, T8, #175). |
| HYG-002 | `api.md:58`; `clients-cli.md:37`; `contracts.md:104`; `deployment.md:69,110,127`; `domain.md:198,217,258,279,344,346`; `extensions.md:9`; `integrations-lsp-mcp.md:67,106`; `prompts-config.md:101`; `task-mode.md:5` | Change-log prose ("Implemented (M9)", "Implementation note") sits inside normative specification text. | Move release status to `docs/plan/` and the ADRs; leave the specification in the present tense. |
| HYG-003 | `domain.md:344,346` (Q13/Q8/Q7/Q14); `prompts-config.md:101` (`#175`); `storage.md:42` (Q14) | Open questions and issue numbers are embedded in prose without a linked decision record. | Replace each with a link to the ADR or issue; keep the question text in `open-questions.md`. |
| HYG-004 | `docs/spec/contracts.md:99,127-128` | The manifest example uses `sha256: "..."`, `signature: "..."`, and "the remaining subtypes follow the same pattern" without marking them illustrative. | Add the sentence "Values are illustrative; hashes and signatures are placeholders." above the block. |
| HYG-005 | `docs/spec/architecture.md:94`; `governance.md:22`; `security.md:32`; `README.md:59`; `packages/sdk/lib/alteri_one_sdk.dart:8`; `extensions/weather/lib/alteri_one_ext_weather.dart:6` | `docs/guides/` is referenced in five places and does not exist; `docs/security/` is described as holding a threat model and key-rotation policy but holds only `signing.md`. | Either add `docs/guides/` and the two security documents, or remove the references and describe the existing `signing.md` only. |
| HYG-006 | `SECURITY.md:15` | The disclosure address is a placeholder and points to a README address that does not exist. | Publish a real monitored address before release, or remove the parenthetical and keep the placeholder clearly marked as pre-release. |
| HYG-007 | MVP scope in `product.md:91-103` and `roadmap.md:5-9`; budgets in `domain.md:138-143`, `prompts-config.md:120-123`, `task-mode.md:73`; StatePublisher caps in `domain.md:268` and `open-questions.md:58`; LSP/MCP examples in `prompts-config.md` and `integrations-lsp-mcp.md`; shutdown in `deployment.md:20,52` | The same facts are stated in two or three places and have already drifted. | Keep one canonical statement per fact and replace the copies with a link. Specific pairs: MVP scope in `roadmap.md`, budgets in `domain.md`, caps in `domain.md`, config examples in `prompts-config.md`. |
| HYG-008 | `docs/spikes/m0-environment.md:42-46`; `m6-context-compaction.md:33,95`; `m8-mcp.md:42-46,152-153`; `m9-triggers-services.md:21,31,70,87,198`; `m3-llamapulse-conformance.md:3` | Spike outcomes are written in the present tense after the work landed, so they contradict later milestones (for example, M0 claims pull diagnostics were verified; the M7 spike used push diagnostics and UTF-16). | Convert each spike outcome to the past tense and date it; correct REM-001, REM-004, REM-005, REM-006, REM-008, REM-009 and REM-024 from the audit evidence. |
| HYG-009 | `packages/contracts/lib/src/tool_spec.dart:9-11`; `runtime/core/lib/src/domain/profile.dart` | The brief suspected `TODO(m1)` and `TODO(M4)`. Both markers are gone; the remaining `TODO(m10)` (`clients/app/lib/main.dart:7`) and `TODO(m11)` (both distribution YAMLs, line 3) point at incomplete milestones. | No action on the removed markers. Replace the stale M1 "Interim hand-written form" comment only if issue #179 is resolved; keep the M10/M11 TODOs. |
| HYG-010 | Whole repository | No reasoning traces, unfinished-work markers, commented-out blocks, or unexplained placeholders were found outside the cases above. | None. |
| HYG-011 | `docs/spec/task-mode.md:5` | The file says "Status: implemented in M6" and then says compaction wiring "is staged with the compaction work", which reads as unfinished. | Replace with "Status: implemented in M6; compaction loop wiring is deferred (ADR-0031)." |

### 4.3 Best practices

| ID | Location | Problem | Suggested fix |
|---|---|---|---|
| BP-001 | All 20 `docs/spec/` topic files | Only a version banner appears at the top; there is no purpose, scope, owner, or last-updated line. `task-mode.md` is the only file with a status. | Add a three-line header to each file: purpose, scope, status. Put the version once in the index. |
| BP-002 | All topic files, line 3 | The specification version lives in 20 places, which is why 3.13 survived in `dart-language.md`. | Keep the version in `index.md` only; use "Part of the AlteriOne specification (see index)" elsewhere. |
| BP-003 | `docs/adr/0005`, `0006`, `0007`, `0030`, `0033` | Five ADRs deviate from the template: `## Decisions` instead of `## Decision`, or no `## Alternatives`. | Accept the decision-list form explicitly in `docs/adr/README.md`, or add the missing section with "None considered". |
| BP-004 | `docs/adr/0002`, `0004`, `0008`, `0009`, `0012`, `0018`, `0023`, `0025` | Status fields are incomplete: superseded or refined decisions are still plain `Accepted`, and several ADRs carry future-tense statuses after the event. | Add `Superseded by` / `Refined by` links per the ADR README. Tracked by #192. |
| BP-005 | `docs/adr/0007` (Per-OS verification section); `0018` (`Part 2 evidence`, "Decision 3 as shipped") | Accepted ADRs were edited after acceptance, contrary to `docs/adr/README.md:6`. | Stop editing accepted ADRs; record later evidence in a new ADR that references the original. |
| BP-006 | `docs/plan/M0.md`–`M9.md` | All ten plans contain the template sections (`Status`, `Specification`, `ADR`, `Acceptance criteria`, `Steps`, `Open checks`, `Outcome`). M3–M9 add `Goal` and `Acceptance commands` consistently. | None. |
| BP-007 | `docs/plan/M5.md:41,45-46,58-59` | Step numbers are out of order (Step 6 before 4 and 5; Step 10 after 13). | Renumber the steps in execution order and keep the original numbers in parentheses. |
| BP-008 | `README.md:63`; `CONTRIBUTING.md:28`; `docs/adr/0014:13`; `.github/workflows/ci.yml:50-52,57` | Flutter is pinned to 3.50.1 in the README/CI and 3.50.0 in ADR-0014; the CI literal is duplicated. | Define one `FLUTTER_VERSION: 3.50.1` at workflow level; add a note to ADR-0014 or a superseding ADR for the patch bump. |
| BP-009 | `extensions/memory_hive/CHANGELOG.md:7-14`; `extensions/lsp/CHANGELOG.md:7,16`; `extensions/workspace/CHANGELOG.md:17`; `packages/client/CHANGELOG.md:7`; `extensions/weather/CHANGELOG.md:7` | CHANGELOG hygiene is uneven: `memory_hive` has no entry for its M5 implementation; `lsp` puts `Unreleased` below `0.3.0`; `workspace` 0.2.0 says SDK `^0.4.0` while pubspec says `^0.7.0`; `client` and `weather` keep implementation under `Unreleased` at 0.1.0. | Add a `memory_hive` 0.1.0/0.2.0 entry for M5 Step 14; move `lsp` Unreleased to the top; correct the workspace range; release or label the client/weather features explicitly. |
| BP-010 | `packages/contracts/README.md:26-27`; `provider_api:7-12`; `sdk:26-27`; `prompts:26-27`; `design:26-27`; `testkit:3,26-27`; `providers/llama_cpp:7-10`; `extensions/weather:3,26-27`; `workspace:26-27`; `lsp:26-27`; `memory_hive:26-27`; `mcp:26-27` | "Not yet functional" and "M2 in progress" are false for eight implemented packages. | Delete the milestone sentences and replace "not yet functional" with a one-line current capability for each package. Tracked by #187. |
| BP-011 | `runtime/core/`, `runtime/cli/`, `runtime/bin/`, `clients/app/`, `clients/site/`, `e2e/`, `apps/` | These areas have no README, so purpose, status, and usage are only in source comments. | Add a short README to each with purpose, status, commands, and a link to the spec section. |
| BP-012 | `README.md:59`; `architecture.md:94`; `governance.md:22`; `sdk` and `weather` doc comments | `docs/guides/` is a dead directory reference. | Create `docs/guides/extension-authoring.md` and `docs/guides/personal-builds.md`, or delete the references. |
| BP-013 | `governance.md:12`; `security.md:32` | The threat model and key-rotation policy are promised but absent from `docs/security/`. | Add the two documents or narrow the text to `signing.md`. |
| BP-014 | `docs/plan/M4.md:26`, `tools/metrics/README.md:45-47`; `tools/metrics/.gitignore:2-3` | The plan cites `report.md`/`report.json` as delivered evidence, but they are gitignored and absent from a clean checkout. | Commit a dated summary under `docs/plan/measurements/` or state the numbers inline in M4 and mark the files disposable. |
| BP-015 | `distributions/minimal/distribution.yaml:10`; `distributions/official/distribution.yaml:9-30` | Package ranges are `^0.0.1` while the workspace packages are 0.1.0–0.3.0; `^0.0.1` cannot match them. | Update to the current ranges, or add a comment that versions are placeholders until M11. |
| BP-016 | `README.md:69-73`; `CONTRIBUTING.md:30,34-39`; `.github/PULL_REQUEST_TEMPLATE.md:4,22,27`; `AGENTS.md:33-35` | Commands use bare `melos`, but the project says Melos is not globally installed; root `dart pub get` also fails because Flutter members exist. | Use `flutter pub get` and `flutter/bin/dart run melos ...` (or `dart run melos` from a Flutter-enabled shell), and state the Flutter requirement in AGENTS, README, and the PR template. |
| BP-017 | `.github/workflows/ci.yml:63-65`; `tools/docs_check/lib/docs_check.dart:42-85` | The CI comment claims link, anchor, and reachability checks; `docs_check` validates local targets only and skips `#` fragments and external URLs. | Reword the comment to "local link targets, forbidden terms, AGENTS/CLAUDE files"; add an anchor checker if anchors are required. |
| BP-018 | `.github/workflows/ci.yml:77-86` | "Specification is English-only" scans `*.md` only, while the policy covers code comments too. | Extend the grep to tracked source files, or rename the step to "Markdown is English-only". |
| BP-019 | `.github/workflows/ci.yml:13-17` | The required-check comment lists two checks and omits the `ci` job that runs analyze/test. | Add `ci` to the required set and update the comment. |
| BP-020 | `README.md:49-57`; `architecture.md:80-83` | The layout tables omit `tools/metrics`, `tools/docs_check`, and `apps/`. | Add the missing rows and remove `apps/` if the directories remain untracked. |
| BP-021 | `docs/spec/api.md:27`; `contracts.md:24,45`; `prompts-config.md:143-176`; `integrations-lsp-mcp.md:25-35,91-104` | Examples disagree: `sessionId` versus `session_id`; run-create omits `mode`; the two MCP examples differ on `max_output_bytes`; the two LSP examples differ on `env_allow` and permissions. | Regenerate the examples from the schemas and golden files, and keep one example per resource. Tracked by #203 (wire) and #190 (examples). |
| BP-022 | Whole repository | Accessibility is clean: badges have alt text, links are descriptive, and no bare "here" links were found. | None. |
| BP-023 | `docs/security/`, README, package READMEs | No secrets, tokens, or real credentials were found; examples use `${env:...}` and `<hex>`. `SECURITY.md` is the only placeholder. | Replace the SECURITY.md placeholder before release; keep secrets out of examples. |
| BP-024 | `docs/spec/index.md:56` | The rule "Each statement lives in exactly one place" is contradicted by the duplicate MVP scope, budgets, caps, config examples, and status text above. | Enforce the rule during review: one canonical section per fact, links elsewhere. |
| BP-025 | `docs/adr/0016:20,48` | The ADR predicts the M4 transport will replace `StdinApprovalChannel`; M4 shipped without it and M9 had to fix approval delivery. | Add a consequence note or a new ADR recording that `StdinApprovalChannel` remains for local use. |
| BP-026 | `clients/app/ios/Runner/Assets.xcassets/LaunchImage.imageset/README.md:1-5` | The only README under `clients/` is unmodified Flutter boilerplate with a macOS-only command. | Replace it with a client README at `clients/app/README.md`; leave the asset note as an asset note. |
| BP-027 | `tools/metrics/README.md:45-47` | The README says the recorded values live in `report.md`/`report.json`, but both are gitignored. | Say the files are generated and point to the committed summary or M4 text. |
| BP-028 | `docs/spikes/m0-environment.md:16,23` | References `/tmp/opencode/schemantic_spike`, which does not exist. | Link `docs/spikes/schemantic_spike.md`. |
| BP-029 | `e2e/AGENTS.md:5-6`; `docs/spec/testing.md:14` | The documents say real LLM/LSP servers run on a schedule and that local and remote modes are both exercised; no scheduled workflow or remote e2e exists. | Reword to "manual / before release" and "local mode today; remote mode after M4b". |
| BP-030 | `docs/spec/index.md:33` | The reading map row still says "Dart 3.13 language rules". | Change to "Dart 3.14 language rules". |

## 5. Documentation versus implementation

### 5.1 Hypotheses from the brief

| Hypothesis | Result | Evidence |
|---|---|---|
| README describes an older milestone state | Confirmed. README says M2 in progress while M0–M9 are Done. | `README.md:11,76`; `docs/plan/M2.md:3`–`M9.md:3`; #187. |
| M5 and M9 plan checkboxes may not match code | Confirmed in both. M5's official-build claim is stale and T11/T19 disagree; M9's macOS service claim exceeds the test. | #180, #184. |
| `docs/plan/M4b` has no plan file while the roadmap lists it in the MVP | Confirmed. | `roadmap.md:22`; `docs/plan/`; #196. |
| `clients/app` is a scaffold while M10 wording or "done" claims suggest more | Confirmed. The source says "scaffold only"; the README presents a desktop/web/mobile client without a qualifier. | `clients/app/lib/main.dart:7-28`; `alteri_one_app.dart:5-8`; `README.md:54`; #187. |
| `TODO(m1)` and `TODO(M4)` are stale | Resolved before the audit. Both markers were removed; only a stale M1 "interim" comment remains. | `git log` reconciliation commit; `tool_spec.dart:9-11`; #179. |
| Spec defaults may disagree with code constants | Confirmed for approval timeout, task budget, crash limits, tool/handshake/LSP timeouts, provider base URL, and storage rules. | #197, #198, #199, #200, #206. |

### 5.2 Claim-by-claim results

| ID | Claim | Documentation | Implementation | Status | Issue |
|---|---|---|---|---|---|
| IMPL-001 | M0–M9 current; M2 in progress | `README.md:11,76` | `docs/plan/M2.md:3`–`M9.md:3` all Done | mismatch | #187 |
| IMPL-002 | Tool JSON Schema generated, never hand-written | `README.md:29` | `tool_spec.dart:9-11,39`; ADR-0027:40 | mismatch | #193 |
| IMPL-003 | All `alteri_one_*` packages are published | `README.md:34` | runtime, clients, tools are `publish_to: none` | mismatch | none (editorial) |
| IMPL-004 | Flutter client covers desktop, web, mobile | `README.md:54` | placeholder `MaterialApp`; `alteri_one_app.dart:7` "scaffold only" | mismatch | #187 |
| IMPL-005 | Official build excludes LSP and MCP | ADR-0025:38-42; M5:18; M7:16; M8:17 | `distribution.yaml:22-30` ships both | mismatch | #186 |
| IMPL-006 | Dart floor is 3.13 | ADR-0008:10; `dart-language.md:1` | pubspecs `^3.14.0`; ADR-0014 | mismatch | #188 |
| IMPL-007 | Schemantic is 0.2.x | `contracts.md:31` | `architecture.md:26` `^1.0.0` | mismatch | #189 |
| IMPL-008 | `Budget.standard` 12 steps/60k/180s/2048 | `domain.md:138` | `budget.dart:22` | match | — |
| IMPL-009 | `Budget.task` 200 steps/8h is the task default | `domain.md:139,143`; `task-mode.md:73` | `budget.dart:29`; no production caller; `run_registry.dart:133` uses the profile or standard | mismatch | #198 |
| IMPL-010 | Task `max_tokens` comes from the profile | `task-mode.md:73`; `domain.md:143` | profile loader maps it; `Budget.task`'s 60000 is not the source | mismatch between spec statements | #190 |
| IMPL-011 | Task approval timeout 24 h, then `paused` | `task-mode.md:16-18`; `testing.md:34` | 60 s; timeout is `not_approved`, run continues | mismatch | #197 |
| IMPL-012 | Approval is rejected on timeout | `clients-cli.md:54` | 60 s wire deadline; no client timer | undocumented value | #197 |
| IMPL-013 | Low-importance memory expires after 90 days | `domain.md:208` | no importance, expiry, or TTL in `MemoryEntry` or `memory_hive` | missing | #200 |
| IMPL-014 | Trigger depth default 3 | `domain.md:213` | `trigger.dart:18,24` | match | — |
| IMPL-015 | Per-trigger `max_per_hour` | `domain.md:214` | nullable; null means unlimited; no default | undocumented | #205 |
| IMPL-016 | StatePublisher caps 256/128/64/64/32/64 | `domain.md:268` | `state_publisher.dart:57-64`; tested | match | — |
| IMPL-017 | Tool timeout default | `domain.md:331`; `task-mode.md:42` | 30 s (`tool_spec.dart:42`) | undocumented | #206 |
| IMPL-018 | Extension handshake/unload and LSP wait timeouts | `extensions.md:27,31`; `integrations-lsp-mcp.md:41` | 10 s / 5 s / 5 s | undocumented | #206 |
| IMPL-019 | Crash threshold "several"/"three" | `extensions.md:34`; `integrations-lsp-mcp.md:14` | 5 generic; 3 LSP/MCP | mismatch | #206 |
| IMPL-020 | Global daily spending limit | `domain.md:143`; `task-mode.md:73` | token ledger `daily.max_tokens`; wired and tested | match (token-based) | — |
| IMPL-021 | HTTP body limits 32 KB / 256 KB | `api.md:11` | `http_api.dart:123-126,847-861` | match | — |
| IMPL-022 | Pairing code valid 2 minutes | `api.md:16` | `pairing.dart:11` | match | — |
| IMPL-023 | SSE ping every 15 seconds | `api.md:66` | `sse.dart:62,87,180` | match | — |
| IMPL-024 | Local bind 127.0.0.1 | `api.md:8` | `http_api.dart:177`; `daemon_config.dart:56` | match | — |
| IMPL-025 | Scopes read/read.io/run/approve/admin | `api.md:17` | `scope.dart:11-25` | match | — |
| IMPL-026 | Journal record `v=1` | `storage.md:17-18` | all journal writes `'v': 1` | match | — |
| IMPL-027 | AES key is 32 bytes | `storage.md:48` | key passed through without a length check; official build has no key provider | partial | #200 |
| IMPL-028 | Results >64 KB become artifacts | `storage.md:60` | transcript recorder writes inline | missing | #200 |
| IMPL-029 | Artifact quota 2 GB and 10 MB threshold are configurable | `storage.md:67-68` | constants only; no config key | partial | #200, #205 |
| IMPL-030 | Trigger record without `v` is read as v1 | `storage.md:82` | `hive_trigger_store.dart:77-81` throws | mismatch | #200 |
| IMPL-031 | Approvals are encrypted by default | `storage.md:49` (and contradicts `:21`) | `hive_journal.dart:50-56` stores plaintext | mismatch | #190, #200 |
| IMPL-032 | Shutdown 30 s; systemd RestartSec/TimeoutStopSec/MemoryMax | `deployment.md:20,51-53` | `daemon.dart:87,165,533`; `service_command.dart:316-325` | match | — |
| IMPL-033 | Remote token at least 256 bits | `deployment.md:84` | `token_store.dart:19-21,40` | match | — |
| IMPL-034 | Remote TLS, port 8443, `public_hosts`, pairing rate limit | `deployment.md:79,92-98` | hardcoded localhost hosts; port 0; no TLS; rate limit deferred | missing | #196 |
| IMPL-035 | CLI exit codes 0, 2, 3, 4, 5 | `clients-cli.md:30` | `exit_code.dart:13-28`; also uses 1 | match plus undocumented 1 | #203 |
| IMPL-036 | CLI commands approvals/ext/memory/config/pair/devices/context/logs | `clients-cli.md:16-25` | absent from `cli.dart:107-131` | missing | #195 |
| IMPL-037 | `run --mode` and `--profile` control the run | `clients-cli.md:12` | parsed, not sent; daemon uses one profile and defaults task mode | mismatch | #198 |
| IMPL-038 | `runs resume` resumes from the last checkpoint | `clients-cli.md:34` | `run_service.dart:215-223` resumes from transcript; `task-mode.md:58` agrees | mismatch | #207 |
| IMPL-039 | llama.cpp default base URL `http://127.0.0.1:8080/v1` | `providers.md:56` | `base_url` is required (`llama_cpp_options.dart:54-56`) | mismatch | #199 |
| IMPL-040 | llama.cpp retry 2 and timed/retrying/redacting decorators | `providers.md:36-45,83` | retry parsed but inert; no decorator classes | missing | #199 |
| IMPL-041 | `/health` 200 ready / 503 loading | `providers.md:92` | `llama_cpp_provider.dart:102-126`; also treats 200 + loading | match plus undocumented case | #199 |
| IMPL-042 | Manifest fields contract/sdk/target/provides/permissions/sha256/signature | `contracts.md:108-131` | `manifest.dart:46-86` | match | — |
| IMPL-043 | Memory HTTP routes | `api.md:45-48` | no route in `http_api.dart:227-241` | missing | #194 |
| IMPL-044 | `GET /v1/runs/{id}/invocations/{seq}/io` | `api.md:36` | explicitly absent (`http_api.dart:38-40`) | missing | #194 |
| IMPL-045 | `GET /v1/approvals?pending=true` filters | `api.md:38` | filter ignored (`http_api.dart:590-597`) | mismatch | #194 |
| IMPL-046 | Run create uses `sessionId`/`runId` | `api.md:27` | `session_id`/`run_id`; accepts `mode`; returns `changed_files` | mismatch | #203 |
| IMPL-047 | Run detail returns run state and journal steps | `api.md:29` | returns a model-call step count and changed files | mismatch | #203 |
| IMPL-048 | `GET /v1/doctor` | not in `api.md` | exists (`http_api.dart:237-238,780-791`) | undocumented | #203 |
| IMPL-049 | SSE event set includes extension and trigger events | `api.md:60-67`; `contracts.md:75-83` | only runs/approvals forwarded (`sse.dart:114-117`) | mismatch | #201 |
| IMPL-050 | Persisted `running`/`waitingApproval` runs recover at startup | `storage.md:36-38` | no startup reload | missing | #200 |
| IMPL-051 | Format migrations run before open | `storage.md:78-82` | no schema key or migration registry | missing | #200 |
| IMPL-052 | `runs` box stores run state | `storage.md:9` | only meta/steps/approvals are opened | missing | #200 |
| IMPL-053 | Artifact garbage collection | `storage.md:66` | no GC code | missing | #200 |
| IMPL-054 | Context compaction runs in the loop | `roadmap.md:24`; `M6.md` Done | no compaction in `agent_loop.dart`; ADR-0031:30 defers | missing | #204 |
| IMPL-055 | Doctor validates config, distribution, TLS, token strength | `clients-cli.md:32` | config hardcoded ok; distribution check skipped; TLS/token absent | missing | #202 |
| IMPL-056 | `distribution.yaml` `defaults.profile` selects the profile | `extensions.md:132-133` | codegen omits it; daemon hardcodes `assistant.yaml` | missing | #202 |
| IMPL-057 | `service install` works on Linux and macOS | `M9.md:18` | test generates units via a fake runner; no execution | partial | #184 |
| IMPL-058 | All four section 2.8 metrics measured and met in M4 | `M4.md:26` | report `all_pass:false`; cold start and idle memory `notMeasured` | mismatch | #177 |
| IMPL-059 | AgentEvent subtypes are minimal skeletons | `M1.md:35` unchecked | ten full subtypes with JSON | match, plan stale | #179 |
| IMPL-060 | Workspace shell runs only allowlisted programs | `M6.md:16` | ADR-0030 defers the allowlist; only metacharacters rejected | missing | #185 |
| IMPL-061 | `kill -9` then resume continues | `M6.md:20,71` | e2e uses a graceful stop; true kill -9 deferred | missing | #185 |
| IMPL-062 | Approval decided through HTTP reaches the live channel | `M9.md:16,54` | daemon/resources/e2e tests assert the tool runs once | match | — |
| IMPL-063 | T20 Windows stop and `%APPDATA%` mapping resolved | `M9.md:74`; `open-questions.md:63` | `stop_signal.dart`, `paths.dart`, `daemon_test.dart` | match; ADR-0009 stale | #192 |
| IMPL-064 | Every test file named in M4–M9 exists | plans | 25 files present | match | — |

## 6. Plan drift

Checkbox counts at audit time: M0 23/23, M1 15/17, M2 26/46, M3 16/19, M4 34/36, M5 33/35, M6 31/31, M7 22/22, M8 27/27, M9 28/28. M0 has no checkbox drift; its stale outcome prose is noted in the table.

### M0 — skeleton

| Item | Box | Reality | Issue |
|---|---|---|---|
| Open checks say T16/T17/T19 remain open with mitigations | prose | The M0 spike and later milestones record T16 resolved in M8, T17 in M7, T19 with the 0600 fallback in M5. | none (historical note; see #192) |

### M1 — contracts and core skeleton

| Item | Box | Reality | Issue |
|---|---|---|---|
| T2: `ToolSpec` schemantic annotations; hand-written until the spike passes | unchecked | Still hand-written; ADR-0027 defers regeneration, so unchecked is correct, but the file status says Done. | #179 |
| `AgentEvent` subtype fields beyond `RunStarted` are minimal skeletons; golden tests pin them | unchecked | Ten subtypes with typed fields and JSON; unit round-trips, not goldens. | #179 |

### M2 — domain and loop

| Item | Box | Reality | Issue |
|---|---|---|---|
| T3/T4 `genkit_openai` questions | unchecked | Resolved by dropping that path in ADR-0019. | #181 |
| T10, T11, T15, T16, T17, T18, T19, T20 | unchecked | Resolved in M5–M9 and `open-questions.md:53-63`. | #181 |
| Q10, Q11, Q18 | unchecked | Resolved in M4 (`HomePaths`), ADR-0032 (`Turn.usage`), ADR-0016 (`ApprovalChannel`). | #181 |
| Q7, Q14 | unchecked | Conservative behavior shipped; no explicit resolution. | #181 |

### M3 — llama.cpp provider

| Item | Box | Reality | Issue |
|---|---|---|---|
| Q19 real-llama-server conformance | unchecked | Still a manual release gate. | #178 |
| T5 `response_format` with JSON Schema | unchecked | Still open. | #178 |
| Real-server confirmation of the LlamaPulse contract | unchecked | Still open. | #178 |

### M4 — local mode

| Item | Box | Reality | Issue |
|---|---|---|---|
| All four section 2.8 metrics measured and met | checked | Report `all_pass:false`; two metrics `notMeasured`; Outcome admits it. | #177 |
| T11 per-OS `dart build cli` | unchecked | Linux verified; macOS/Windows manual; `open-questions.md:54` says resolved for Linux. | #177 |
| T20 Windows stop and `%APPDATA%` | unchecked | Resolved 2026-12-05; M9:74 and `open-questions.md:63` say resolved. | #177 |
| Q15 transcript route deferred and unexposed | checked/prose | Route exists and is tested; M4:75 is stale. | #177 |
| Windows stop verified by a path-mapping test | checked | Mapping only; stop tested in `daemon_test.dart:373-439`. | #177 |

### M5 — extensions

| Item | Box | Reality | Issue |
|---|---|---|---|
| Official has LSP/MCP commented out | checked | Current official ships both; later milestones enabled them. | #180, #186 |
| T11 `dart build cli` per OS | unchecked | Resolved for Linux; sub-bullets and `open-questions.md:54` say so. | #180 |
| T19 OS keyring | unchecked | Resolved by the 0600 fallback; keyring remains deferred. | #180 |
| Step numbering | — | Step 6 precedes 4/5; Step 10 follows 13. | #180 |

### M6 — task mode

| Item | Box | Reality | Issue |
|---|---|---|---|
| Workspace "only the allowlist runs" | checked | ADR-0030 and M6:101 defer the allowlist. | #185 |
| `kill -9` then resume continues | checked | E2E says a true kill -9 is deferred; tests a graceful stop. | #185 |
| Context compaction delivered | checked | Design/spike only; agent-loop wiring deferred (ADR-0031:30, M6:102). | #185, #204 |

### M7 — LSP

| Item | Box | Reality | Issue |
|---|---|---|---|
| Official excludes MCP | checked | Official ships MCP; the same file says so at M7:45. | #183, #186 |
| Real-server e2e runs on a schedule | checked | No scheduled workflow exists; the test is manual/soft-skip. | #183 |

### M8 — MCP

| Item | Box | Reality | Issue |
|---|---|---|---|
| LSP stays out of official | checked | Official ships LSP (M7); no negative assertion exists. | #182, #186 |
| Plan paths `daemon_schema.dart` and `http_transport.dart` | checked | Actual files are `mcp_schema.dart` and `host_http_transport.dart`. | #182 |

### M9 — triggers and services

| Item | Box | Reality | Issue |
|---|---|---|---|
| Service install works on Linux and macOS | checked | Test generates unit/plist strings via a fake runner; no systemd/launchctl execution. | #184 |
| Approvals-through-API references Step 6 | checked | It is Step 7. | #184 |
| Approvals through API end-to-end | checked | Confirmed by daemon, service, and e2e tests. | none (match) |

## 7. Issues opened

| Issue | Category | Title |
|---|---|---|
| #177 | plan-drift | M4 overclaims metrics and contradicts itself on T11, T20, and Q15 |
| #178 | plan-drift | M3 is Done while Q19, T5, and the real-server confirmation are open |
| #179 | plan-drift | M1 is Done while T2 and the AgentEvent checklist item are stale |
| #180 | plan-drift | M5 says official excludes lsp/mcp and leaves T11/T19 inconsistent |
| #181 | plan-drift | M2 is Done while 15 resolved checks remain unchecked |
| #182 | plan-drift | M8 says lsp stays out of official and names two wrong file paths |
| #183 | plan-drift | M7 says official excludes mcp; the same file and the distribution say it ships mcp |
| #184 | plan-drift | M9 says service install works on macOS and misnumbers the approvals step |
| #185 | plan-drift | M6 checks allowlist, kill -9, and full compaction that the same file says are deferred |
| #186 | doc-conflict | Official build contents disagree across ADR-0025, M5/M7/M8, ADR-0035, and distribution.yaml |
| #187 | doc-conflict | README and 13 package READMEs say M2/M3/M4 is in progress while M0–M9 are Done |
| #188 | doc-conflict | Dart 3.13 and 3.14 are both stated as the project floor |
| #189 | doc-conflict | Schemantic is described as 0.2.x and 1.0.0 in different files |
| #190 | doc-conflict | The spec contradicts itself on approvals encryption, trigger rejection, doctor /tools, max_tokens, and bloc_signals |
| #191 | doc-conflict | ADR-0013 points the client UI at M9; the roadmap puts it at M10 |
| #192 | doc-conflict | ADR supersession bookkeeping is incomplete |
| #193 | doc-conflict | README claims ToolSpec JSON Schema is generated; contracts and ADR-0027 say it is hand-written and deferred |
| #194 | implementation-gap | Documented memory HTTP routes, the invocations I/O route, and the pending filter do not exist |
| #195 | implementation-gap | Eight documented CLI command groups are not implemented |
| #196 | implementation-gap | Remote mode (M4b) is in the MVP roadmap but absent and has no plan file |
| #197 | implementation-gap | Approval timeout is 60 seconds and refuses the call, not 24 hours and paused |
| #198 | implementation-gap | Budget.task is dead code; task runs use Budget.standard; --mode/--profile do not control execution |
| #199 | implementation-gap | llama.cpp retry/decorators are documented but absent; base_url has no default |
| #200 | implementation-gap | Storage and memory behaviors documented but not implemented |
| #201 | implementation-gap | SSE forwards only runs and approvals; extension and trigger events never reach clients |
| #202 | implementation-gap | Doctor checks and profile/distribution selection are documented but effectively no-ops |
| #203 | undocumented-behavior | HTTP wire shape, extra routes, status codes, error codes, and exit code 1 are undocumented |
| #204 | implementation-gap | Context compaction is assigned to M6 and M6 is Done, but the agent loop has no compaction |
| #205 | undocumented-behavior | Several config keys, env vars, and journal record kinds are not in the spec |
| #206 | undocumented-behavior | Concrete timeout and crash-limit constants are absent from the spec |
| #207 | implementation-gap | runs resume restarts from the transcript, not the last checkpoint |

Existing issues used instead of new ones: #175 tracks loaded-extension risk validation (`prompts-config.md:101`), which this audit confirmed is still open; #45 is the M11 site toolchain issue and is unrelated.

## 8. Recommended order of work

1. **Correct the public status and the first architecture claim.** Fix `README.md` and the 13 package READMEs (#187), and rewrite the ToolSpec sentence (#193). This is the first thing a new reader sees and it currently misstates both progress and the schema design.
2. **Reconcile the official-build record.** Resolve #186 and #192 together: one factual statement of what `official` ships, and status/forward links for ADR-0002, 0004, 0008, 0009, 0012, 0018, 0023 and 0025. The current contradiction spans an accepted ADR, three Done plans, and the build input.
3. **Repair the plan checkboxes.** Work through #177–#185 in milestone order, checking resolved items and qualifying false Done claims. Do this before writing new plans so the tracking baseline is honest.
4. **Close the safety-relevant gaps first.** #197 (approval timeout and `paused`), #185 (allowlist and kill -9 claims), and #190/#200 (approvals encryption) affect behavior the documentation presents as a guarantee. Either implement the guarantee or state the limitation prominently.
5. **Decide M4b.** #196 is an MVP milestone with no plan and no code. Either schedule it before M10 or move it out of the MVP and update `roadmap.md`, `deployment.md`, and `product.md`.
6. **Align the API and CLI surfaces.** #194, #195, #203: implement the missing routes/commands or mark them post-MVP; document the real wire names, status codes, error codes, and exit code 1.
7. **Align budgets, selection, providers, and storage.** #198, #199, #200: choose code or doc for task budgets, profile/mode selection, provider defaults and retries, and the storage migration/artifact/retention rules.
8. **Close the event and doctor gaps.** #201 and #202: forward extension/trigger SSE topics and make the doctor checks real, or narrow the documentation.
9. **Resolve the remaining version and constant drift.** #188, #189, #205, #206: one Dart floor, one schemantic version, documented config keys, and documented timeout/crash values.
10. **Finish the editorial pass.** Apply the LANG, HYG and BP fixes, add the missing READMEs and guides, repair CHANGELOGs and commands, then extend `docs_check` to anchors and section references and add the `ci` job to the required checks.
11. **Stabilize the M7 e2e test.** Raise the 5-second `_awaitFinished` deadline in `e2e/test/alteri_one_m7_e2e_test.dart:697-705` or serialize the real-language-server files, so `melos run ci` stops failing intermittently. This is verification work, not documentation work, but it gates every later documentation change.

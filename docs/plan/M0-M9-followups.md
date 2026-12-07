# Milestone M0–M9 follow-ups: deferred in-scope features

- Status: Done (B1–B8 done; B9 declined, post-MVP per ADR-0053)
- Specification: `docs/spec/domain.md` (sections 8.1–8.10), `docs/spec/storage.md` (sections 15.1, 15.6, 15.7), `docs/spec/providers.md` (section 12), `docs/spec/prompts-config.md` (sections 13–14), `docs/spec/roadmap.md` (section 24)
- ADR: ADR-0031 context compaction; residual decisions of ADR-0030 (extension→host call channel), ADR-0036 (trigger persistence, Q24), ADR-0017 (untrusted boundary, T8); post-MVP decisions ADR-0052 (OS keyring), ADR-0053 (shell risk downgrade), ADR-0054 (loaded-extension `workspaceRoot()`)
- Tracking issue: #218

## Goal

Issue #218 records the features the M0–M9 plans list as in scope but deferred
without being wired. B1–B8 are done; the call-time risk downgrade (B9) was
declined by B8 and recorded as post-MVP. Each batch either implemented its
feature with a test covering the negative path or moved it to an explicit
post-MVP decision with an ADR. Batches marked **needs owner approval** must not
start until the owner agrees.

## Acceptance criteria

- [x] Each batch is implemented with a test that covers the negative path, or is moved to an explicit post-MVP decision with an ADR (issue #218 acceptance).
- [x] `dart run melos run ci`, `docs_check` and `codegen_check` stay green after every batch.

## Batches

Each batch is an ordered set of steps; within a batch, steps run in order. A
batch marked **needs owner approval** waits for the owner before any code is
written, because it changes a public API, a security control, or an accepted
spec decision.

### B1 — Context compaction (ADR-0031)

Done in PR #224. In scope: accepted ADR-0031 and `docs/spec/storage.md`
section 15.7. No owner approval needed.

- [x] Step 1: Add the domain type and journal record — `CompactionRecord` in `runtime/core/lib/src/domain/compaction.dart`, `appendCompaction`/`compactionsForRun` on `JournalPort`, the `kind: 'compaction'` record in `HiveJournal`, and the public export. Tests: `runtime/core/test/infrastructure/hive_journal_test.dart`.
- [x] Step 2: Add the pure compaction module — trigger estimate, summary through `LlmPort`, deterministic extractive fallback, and taint union. Tests: `runtime/core/test/application/context_compaction_test.dart`.
- [x] Step 3: Wire compaction into the agent loop — compact before a model call that would exceed the window and write the record before the next model record. Tests: `runtime/core/test/application/agent_loop_test.dart` and `runtime/core/test/di/injection_test.dart`.
- [x] Step 4: Rebuild the compacted context on resume from the last compaction record. Tests: `runtime/core/test/application/run_service_test.dart`.
- [x] Step 5: Update `docs/spec/storage.md` section 15.7 and the plan outcome.

Follow-up: compaction is wired for `task` runs only (ADR-0031, section 15.7);
extending it to `chat` and `resident` needs an owner decision and is not part of
B1.

### B2 — Durable trigger-rejection records (ADR-0036 Q24 residual)

Done in PR #225 and [ADR-0047](../adr/0047-durable-trigger-rejection-records.md).
The owner approved persistence; the decision text is in that ADR.

- [x] Step 1: Add `TriggerRejectionStorePort` and the bounded `HiveTriggerRejectionStore` box next to `triggers`, keyed by trigger and decoded before matching.
- [x] Step 2: Wire the cubit to persist each rejection, seed the in-memory log on startup, and swallow a failing store so admission is unchanged.
- [x] Step 3: Verify round-trip, reopen persistence, retention, per-trigger independence, a failed append, and a throwing seed. Tests: `runtime/core/test/infrastructure/journal/hive_trigger_rejection_store_test.dart` and `runtime/core/test/application/triggers_cubit_test.dart`.

### B3 — Per-run host for loaded extensions (ADR-0030 residual)

Done in [ADR-0048](../adr/0048-run-time-host-grant-resolution.md).

- [x] Step 1: Plumb the scope — nullable `RunHostScope.root`, `isClosed`, `loadedHost`, an async `RunHostScope.run` that closes the scope, `attachHostGrant` on the transport, and a scope published for every run; remove the dead `hostApiFactory` plumbing. Tests: `runtime/core/test/application/run_host_scope_test.dart`, `runtime/core/test/infrastructure/daemon/run_registry_test.dart`, `runtime/core/test/infrastructure/daemon/host_scope_test.dart`, `runtime/core/test/application/extensions_bloc_test.dart`.
- [x] Step 2: Resolve a loaded `host.request` from the caller's run scope — in-flight attribution, one-non-closed-scope rule, per-scope-identity host cache, restored op error mapping, and the security negatives. Tests: `runtime/core/test/infrastructure/extension/isolate_extension_transport_test.dart`.

### B4 — Wire `Budget.task()` as the task-mode default

Done in [ADR-0049](../adr/0049-task-mode-default-budget.md). The owner approved
the change on 2026-12-07, which reverses the "not wired / post-MVP" statement in
`docs/spec/domain.md` section 8.3 and `docs/spec/task-mode.md` section 29.5.

- [x] Step 1: Record an absent `budget` block on `Profile` (`budgetConfigured`); `Profile.budget` keeps its parsed standard value. Tests: `runtime/core/test/application/config/profile_loader_test.dart`.
- [x] Step 2: Select the budget by run mode in `RunRegistry`: a `task` run without a block gets `Budget.task()`, an explicit block wins, and `chat`/`resident` keep the profile budget. Tests: `runtime/core/test/infrastructure/daemon/run_registry_test.dart`.
- [x] Step 3: Update `docs/spec/domain.md` section 8.3, `docs/spec/task-mode.md` section 29.5, and the M6 plan.

### B5 — Implement `packages/prompts` (dotprompt, T8/ADR-0017)

Done in `feat/218-b5-prompts` (issue #218). The owner approved the public API
change and the Q-3 rule: templates receive untrusted fragments already wrapped
by the caller, and the package never builds or re-implements the delimiter.

- [x] Step 1: Add `PromptFile.parse` (model, input schema, template; reject missing/non-map frontmatter, unsupported schema keywords, empty template, linter violations).
- [x] Step 2: Add `InputValidator` (type, required, enum, nested object/array, `additionalProperties: false`; errors name the field path and never echo a value).
- [x] Step 3: Add `PromptRenderer` returning `RenderedMessage`s, with `{{ }}`, `{{{ }}}`, `{{#each}}`, `{{#if}}` and role sections; input is validated before rendering.
- [x] Step 4: Add `TemplateLinter` (triple braces only for `untrusted_` names, including inside `{{#each}}`), the T8 spike, and the mandatory injection test.
- [x] Step 5: Export the API, write the README and CHANGELOG, bump to 0.2.0, and update section 13 of the spec. Core adoption stays B6.

### B6 — Adopt the prompts package in the core context builder

Done in `feat/218-b6-core-prompts` (issue #218), after B5. The core now renders
the profile's `.prompt` file through the shared package; no new decision, but it
depended on B5 landing first.

- [x] Step 1: `PromptContextBuilder` reads `<config>/prompts/<profile.prompt>.prompt` and renders it with `PromptFile.parse`, `InputValidator` and `PromptRenderer`; the trusted fields keep plain names, and the run prompt (external content, because a webhook makes the request body the run prompt) is exposed only as `untrusted_prompt`.
- [x] Step 2: The run prompt and an untrusted fragment are wrapped by the core's `wrapUntrusted` with the run's `UntrustedBoundary` before rendering; the builder never builds or duplicates the delimiter.
- [x] Step 3: A missing, unparsable, or schema-invalid file, an empty render, a role the opening context cannot carry, a missing boundary, a trusted `untrusted_` input name, or a fragment-name collision reports a warning through the builder's diagnostics sink and returns the built-in context, so a bad prompt file never fails a run. The fallback keeps the existing skills listing plus run prompt byte-for-byte. Tests: `runtime/core/test/application/agent/context_builder_test.dart` and `runtime/core/test/application/untrusted_injection_test.dart`.
- [x] Step 4: Install the configuration `prompts/` directory and a stderr warning sink in the daemon (`registerPromptDirectory`, `registerPromptWarning`) and document the core rendering and fallback rule in `docs/spec/prompts-config.md` section 13.3.

Note: [ADR-0017](../adr/0017-untrusted-boundary-wrapping.md) Consequences still say dotprompt rendering and the template linter remain open. Accepted ADRs are not edited without owner approval; a one-line amendment removing that stale line is owed once the owner approves.

### B7a — Map `models.*` into provider options

Done in [ADR-0050](../adr/0050-models-config-provider-options.md). The owner
approved turning `models.*` into validated configuration on 2026-12-07, which
replaces the "post-MVP" statements in `docs/spec/prompts-config.md` section 14.3
and `docs/spec/providers.md` section 12.3. Added the `models` schema, the
`ModelConfig` value, the loader wiring in `Daemon.load`, and the composition-root
resolution; the provider decorator chain stays B7b.

- [x] Step 1: Add `runtime/core/lib/src/config/models_schema.dart` with `additionalProperties: false` on every object and regenerate `models_schema.g.dart` with `build_runner`.
- [x] Step 2: Add `ModelConfig` (`runtime/core/lib/src/domain/model_config.dart`) and `ModelsConfigLoader`: substitute `${env:NAME}` before validation, reject unknown keys by name, and expose `DaemonConfig.models`. Tests: `runtime/core/test/application/config/models_config_test.dart`.
- [x] Step 3: Resolve `models[profile.model]` in `_llmFromProviders` and pass its options to `probe`/`create`; fail closed with a model-naming, secret-free message when it is absent; `doctor` reads the typed `base_url`. Tests: `runtime/bin/test/serve_llm_config_test.dart`.
- [x] Step 4: Record the decision and update `docs/spec/prompts-config.md` section 14.3 and `docs/spec/providers.md` section 12.3.

### B7b — Provider decorator chain (`TimedLlm` / `RetryingLlm` / `RedactingLlm`)

Done in [ADR-0051](../adr/0051-provider-decorator-chain.md). The owner approved
the chain, the fixed order, the retry policy, the redaction rule and its source,
and keeping the provider timeout beside `TimedLlm` on 2026-12-07. `retry.attempts`
is now effective.

- [x] Step 1: Add `TimedLlm`, `RetryingLlm`, and `RedactingLlm` in `runtime/core/lib/src/application/agent/llm_decorators.dart`; export them from the core barrel. Tests: `runtime/core/test/application/llm_decorators_test.dart`.
- [x] Step 2: Wire the fixed chain into `AgentDepsFactory.forRun` and add `registerLlmTuning` over `RuntimeConfig`. A timed-out attempt is journaled failed once per attempt. Tests: `runtime/core/test/application/journaling_llm_test.dart` and `runtime/core/test/di/injection_test.dart`.
- [x] Step 3: Pass the profile's `models` entry `timeout_seconds`, `retry.attempts`, and `api_key` from the composition root through `Daemon.start`; with no `models` block there is no timeout decorator, one call, and no configured secret.
- [x] Step 4: Record the decision and update `docs/spec/providers.md` section 12.2 and `docs/spec/security.md`.

### B8 — Post-MVP ADRs for OS keyring, shell risk downgrade, loaded-extension `workspaceRoot()`

Done in [ADR-0052](../adr/0052-os-keyring-post-mvp.md),
[ADR-0053](../adr/0053-shell-risk-downgrade-post-mvp.md) and
[ADR-0054](../adr/0054-loaded-workspace-root-post-mvp.md).

- [x] OS keyring: the `0600` key file stays the store (Windows relies on the
  per-user ACL); implementing a keyring needs a dependency not in
  `docs/spec/architecture.md` and a Secret Service absent in this container; the
  revisit trigger is a keyring dependency being approved (ADR-0052).
- [x] Shell risk downgrade: an allowlisted command keeps `Risk.destructive`; the
  downgrade would need `PolicyGate` to see tool-call arguments (a decision-point
  change, invariant 3), and the allowlist already removes the risk class that
  mattered (ADR-0053).
- [x] Loaded-extension `workspaceRoot()`: `null` stays (fail-closed by design);
  delivering the run root needs a new frame/op in `packages/contracts` and
  `packages/sdk`, and loaded-mode MCP/LSP are unsupported (ADR-0054).
- [x] Update `docs/spec/security.md` section 17.2, `docs/security/signing.md`,
  T19, `docs/spec/task-mode.md` section 29.1, `docs/spec/extensions.md`, the M6
  and M7 plans, and this plan.

### B9 — Implement the call-time risk downgrade (conditional)

Not started: B8 kept the downgrade out of the MVP ([ADR-0053](../adr/0053-shell-risk-downgrade-post-mvp.md)).
A command matching the shell allowlist still runs at `destructive`; the
downgrade to `write` would need an owner-approved `PolicyGate` decision-point
change so the gate can see tool-call arguments.

## Open checks [VERIFY]

- [x] T18: context compaction quality — goals and open items preserved (resolved in the spike; B1 verifies the loop wiring keeps the property).
- [x] T8: dotprompt rendering (B5) — closed: dotprompt 2.0.1 has no strict mode, so `InputValidator` rejects a missing input before rendering (spike `packages/prompts/test/strict_mode_spike_test.dart`).
- [x] Q24: durable trigger-rejection records (B2) — resolved by ADR-0047 and `HiveTriggerRejectionStore`.

## Outcome

B1 landed (PR #224): the `CompactionRecord` and `kind: 'compaction'` journal
record, the pure compaction module, the agent-loop trigger at 75 % of the
provider-reported window (off when it is null), and the resume rebuild from the
last record. B2 landed (PR #225): the bounded durable rejection store behind
`TriggerRejectionStorePort`, seeded into the in-memory log on startup. B3 landed
on `feat/218-b3-per-run-host`: every run publishes a host scope, and a loaded
extension's host call is resolved from the call's run with the static
owner-approved grant and the run's confinement (ADR-0048). B4 landed: a task run
whose profile has no `budget` block defaults to `Budget.task()`, an explicit
block wins, and `chat`/`resident` keep the profile budget (ADR-0049). B7a landed:
`models.*` is validated configuration, the profile's `model` selects an entry,
its options reach the provider, and a missing entry fails closed with a
model-naming message (ADR-0050). B7b landed: `RetryingLlm` makes
`retry.attempts` effective, `TimedLlm` bounds each attempt, and `RedactingLlm`
removes the configured keys and bearer tokens from thrown errors (ADR-0051).
B5 landed on `feat/218-b5-prompts`: `packages/prompts` now renders `.prompt`
files through dotprompt 2.x with `PromptFile.parse`, `InputValidator`,
`PromptRenderer`, and `TemplateLinter`; 33 package tests include the T8 spike
and the injection case. B6 landed on `feat/218-b6-core-prompts`: the core
context builder renders the installed profile's `<config>/prompts/<id>.prompt`
through that package, passes run context fragments pre-wrapped by the core
boundary under `untrusted_` names, and falls back to the original skills
listing plus run prompt with a warning when the file is missing, unparsable, or
schema-invalid, so a bad prompt file never fails a run. B8 landed: the three
remaining deferrals are explicit post-MVP decisions — the OS keyring is post-MVP and the `0600` key
file stays the store (ADR-0052), an allowlisted shell command keeps
`Risk.destructive` (ADR-0053), and a loaded extension's `workspaceRoot()` stays
`null` (ADR-0054) — with the spec, security policy, T19, both affected milestone
plans and this plan updated. B9 did not start: B8 kept the downgrade out of the
MVP. ADR-0017's Consequences still say dotprompt rendering and the template
linter remain open; both have now landed (B5/B6), so a one-line amendment
removing that stale line is owed once the owner approves it (accepted ADRs are
not edited without owner approval). All batches are finished; what landed, what
was postponed, and any decision that changed is recorded here.

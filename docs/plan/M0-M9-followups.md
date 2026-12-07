# Milestone M0–M9 follow-ups: deferred in-scope features

- Status: In progress (B1 in progress; B2–B9 not started)
- Specification: `docs/spec/domain.md` (sections 8.1–8.10), `docs/spec/storage.md` (sections 15.1, 15.6, 15.7), `docs/spec/providers.md` (section 12), `docs/spec/prompts-config.md` (sections 13–14), `docs/spec/roadmap.md` (section 24)
- ADR: ADR-0031 context compaction; residual decisions of ADR-0030 (extension→host call channel), ADR-0036 (trigger persistence, Q24), ADR-0017 (untrusted boundary, T8)
- Tracking issue: #218

## Goal

Issue #218 records the features the M0–M9 plans list as in scope but deferred
without being wired: context compaction, `Budget.task()`, dotprompt rendering,
the provider decorator chain, durable trigger rejections, a per-run host for
loaded extensions, and the call-time risk downgrade. Each batch either
implements its feature with a test covering the negative path or moves it to an
explicit post-MVP decision with an ADR. Batches marked **needs owner approval**
must not start until the owner agrees.

## Acceptance criteria

- [ ] Each batch is implemented with a test that covers the negative path, or is moved to an explicit post-MVP decision with an ADR (issue #218 acceptance).
- [ ] `dart run melos run ci`, `docs_check` and `codegen_check` stay green after every batch.

## Batches

Each batch is an ordered set of steps; within a batch, steps run in order. A
batch marked **needs owner approval** waits for the owner before any code is
written, because it changes a public API, a security control, or an accepted
spec decision.

### B1 — Context compaction (ADR-0031)

In scope: accepted ADR-0031 and `docs/spec/storage.md` section 15.7. No owner
approval needed.

- [x] Step 1: Add the domain type and journal record — `CompactionRecord` in `runtime/core/lib/src/domain/compaction.dart`, `appendCompaction`/`compactionsForRun` on `JournalPort`, the `kind: 'compaction'` record in `HiveJournal`, and the public export. Tests: `runtime/core/test/infrastructure/hive_journal_test.dart`.
- [x] Step 2: Add the pure compaction module — trigger estimate, summary through `LlmPort`, deterministic extractive fallback, and taint union. Tests: `runtime/core/test/application/context_compaction_test.dart`.
- [x] Step 3: Wire compaction into the agent loop — compact before a model call that would exceed the window and write the record before the next model record. Tests: `runtime/core/test/application/agent_loop_test.dart` and `runtime/core/test/di/injection_test.dart`.
- [x] Step 4: Rebuild the compacted context on resume from the last compaction record. Tests: `runtime/core/test/application/run_service_test.dart`.
- [x] Step 5: Update `docs/spec/storage.md` section 15.7 and the plan outcome.

Follow-up: compaction is wired for `task` runs only (ADR-0031, section 15.7);
extending it to `chat` and `resident` needs an owner decision and is not part of
B1.

### B2 — Durable trigger-rejection records (ADR-0036 Q24 residual)

**Needs owner approval; not started.** Rejections live in
`TriggersState.rejections` in memory only; persisting them changes the trigger
store contract.

### B3 — Per-run host for loaded extensions (ADR-0030 residual)

**Needs owner confirmation; not started.** Loaded extensions get one host grant
attached at load; a per-run host is the residual of ADR-0030 and a loaded `lsp`
extension returns `null` from `workspaceRoot()` (fail-closed).

### B4 — Wire `Budget.task()` as the task-mode default

**Needs owner approval; not started.** `Budget.task()` is dead code today:
`profile_loader.dart` always uses `Budget.standard()`, and
`docs/spec/domain.md:144` admits the task budget is not wired. Wiring it
contradicts that spec line, so the owner decides first.

### B5 — Implement `packages/prompts` (dotprompt, T8/ADR-0017)

**Needs owner approval; not started.** The package is a scaffold; implementing
dotprompt is the first public package API and falls under the semver and
"ask before a public API change" rules.

### B6 — Adopt the prompts package in the core context builder

After B5. Replace the core wrapper reference implementation with the shared
package; no new decision, but it depends on B5 landing first.

### B7a — Map `models.*` into provider options

**Needs owner approval; not started.** `docs/spec/providers.md` section 12
specifies the mapping; it is not implemented and changes the provider config
surface.

### B7b — Provider decorator chain (`TimedLlm` / `RetryingLlm` / `RedactingLlm`)

**Needs owner approval; not started.** The decorators are a design target;
`retry.attempts` is inert and `base_url` has no default.

### B8 — Post-MVP ADRs for OS keyring, shell risk downgrade, loaded-extension `workspaceRoot()`

Record the three deferred decisions as explicit post-MVP ADRs (T19 OS keyring,
the call-time shell risk downgrade, and the fail-closed loaded-extension
`workspaceRoot()`), so each is a decision rather than an unlisted gap.

### B9 — Implement the call-time risk downgrade (conditional)

**Needs a `PolicyGate` decision; not started.** A command matching the shell
allowlist still runs at `destructive`; the downgrade to `write` is deferred
(ADR-0030/ADR-0039). Only starts if B8 keeps the downgrade in scope and the
owner accepts the `PolicyGate` change.

## Open checks [VERIFY]

- [x] T18: context compaction quality — goals and open items preserved (resolved in the spike; B1 verifies the loop wiring keeps the property).
- [ ] T8: dotprompt rendering (B5) — stays unresolved until the package is implemented or moved to a post-MVP decision.
- [ ] Q24: durable trigger-rejection records (B2) — stays unresolved until the owner approves persistence or moves it to post-MVP.

## Outcome

B1 landed: the `CompactionRecord` and `kind: 'compaction'` journal record, the
pure compaction module, the agent-loop trigger at 75 % of the
provider-reported window (off when it is null), and the resume rebuild from the
last record. B2–B9 are not started. What landed, what was postponed, and any
decision that changed is recorded here as each batch closes.

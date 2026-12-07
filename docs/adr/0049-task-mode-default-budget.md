# 0049. Task runs default to the task budget

- Status: Accepted
- Date: 2026-12-07

## Context

M6 Step 2 added `Budget.task()` (200 steps, 8 hours, 60 000 tokens, 2 048 output
tokens) but never wired it: `ProfileLoader` returned `Budget.standard()` for a
profile with no `budget` block, and `RunRegistry` used `profile.budget` for every
mode. `docs/spec/domain.md` section 8.3 and `docs/spec/task-mode.md` section 29.5
recorded the task budget as post-MVP unless a profile configured the larger
limits. A task run therefore stopped after 12 steps or 3 minutes by default,
which contradicts the M6 plan. Issue #218 records the gap as batch B4; the owner
approved reversing the "not wired / post-MVP" statement on 2026-12-07.

## Decision

- `Profile` gains `budgetConfigured`: `true` when the YAML set a `budget` block,
  and `true` by default for a profile built in code, whose `budget` is therefore
  always explicit. `ProfileLoader` passes `config.budget != null`.
- `RunRegistry.createRun` selects the run budget by mode: a `task` run whose
  profile has no explicit block gets `Budget.task()`; an explicit block wins in
  every mode; `chat` and `resident` runs keep the profile budget.
- `Profile.budget` keeps its parsed value, `Budget.standard()` when the block is
  absent, so every other consumer of a profile is unchanged.
- `max_tokens` remains owned by the profile: the `Budget.task()` value is only
  the fallback when the profile configured no budget at all.

## Alternatives

- **Infer absence by comparing `profile.budget` to `Budget.standard()`.**
  Rejected: a profile that explicitly sets exactly the standard values is
  indistinguishable, and an explicit block must always win.
- **Make `Profile.budget` nullable.** Rejected: it churns every call site and
  forces a nullable budget through the loop and the run.
- **Leave `Budget.task()` unwired and record it as post-MVP.** Rejected by the
  owner: M6 specifies the task budget as in scope.
- **Use `Budget.task()` for every mode.** Rejected: `chat` and `resident` runs are
  short interactive runs and keep the 12-step, 3-minute standard budget.

## Consequences

- A task run with no budget block can now use up to 200 steps and 8 hours. A run
  that would have stopped at the standard budget now keeps going; profiles that
  set a block are unchanged.
- Chat and resident runs are unchanged, and the parsed `Profile.budget` keeps the
  standard defaults when the block is absent.
- Verified by `runtime/core/test/infrastructure/daemon/run_registry_test.dart`
  (task default, explicit standard block kept, explicit wins, chat keeps the
  profile budget),
  `runtime/core/test/application/config/profile_loader_test.dart` (flag absent
  and present), and the existing `Budget.task()` step-cap loop test in
  `runtime/core/test/application/agent_loop_test.dart`.

## Known gap

No client path sends a run `mode` today: `AlteriOneClient.createRun` has no mode
parameter, so the CLI `chat` and `run` commands send nothing and the wire default
of `POST /v1/runs` makes those runs `task` runs. A `chat` or `run` command
against a profile with no `budget` block therefore gets `Budget.task()` (200
steps, 8 hours) and the task approval timeout and compaction scope. The same gap
was previously unobservable because every mode shared the profile budget (and
because the 200-step limit was never wired). Fixing it needs a `mode` parameter
on the client and the CLI commands (issue #227); until then, a chat profile that
wants the standard budget must set an explicit `budget` block.

# 0038. Approval timeout policy for task, chat, and resident runs

- Status: Accepted
- Date: 2026-12-05

## Context

ADR-0016 introduced the interactive approval channel and one 60-second
`defaultApprovalTimeout` for every run mode. `docs/spec/domain.md` section 8.8
and `docs/spec/task-mode.md` later required a different policy for a task: a
task is resumable, so a missing answer should pause it rather than refuse the
step and let it continue. The implementation applies a 24-hour timeout to a
task approval and requests the run's pause signal, but the decision was only in
the specification text and in code comments; no ADR recorded it.

The change also exposed two boundaries that need a decision, not an accident:
what a multi-call step does after one approval times out, and what a subtask
does, because a subtask has no pause signal of its own.

## Decision

Each run mode has its own approval timeout, selected by `RunMode` in
`ChannelApprovalService.timeoutFor` and in the `_RunApprovalBridge` that stamps
the journal record:

- **Task: 24 hours.** When no answer arrives, the timeout is journalled as
  `timeout` and the tool call is denied. The top-level task run's pause signal
  is requested; the loop reads it at the next step boundary and returns
  `RunPaused`, settling the run to `paused` without a `run.finished`. The run
  stays resumable from its transcript, and an approval is never granted by a
  timeout.
- **Chat and resident: 60 seconds.** When no answer arrives, the timeout is
  journalled as `timeout`, the call is denied, and the run continues. Neither
  mode has a pause/resume contract, so refusing and continuing is the only
  valid outcome. The timeout latches nothing: a later approval in the same
  execution still prompts normally.
- **One timeout per top-level task execution.** The first timeout of the
  top-level task run marks the bridge timed out and completes a shared abort.
  Every later `ask` of that task execution returns denied on entry, and an ask
  already in flight races its decision against the abort, is abandoned in the
  decision sink, and returns denied. A multi-call step therefore waits one
  timeout window, not one per call, and the pause is requested once. Only the
  top-level task run latches this state; a chat or resident timeout is one
  ask's refusal, and a subtask timeout never reaches it.
- **A subtask does not pause the parent.** A subtask shares the parent's
  bridge but runs with its own run id and no pause signal, so a subtask timeout
  is a denial that lets the subtask finish; it never moves the parent to
  `paused` and leaves the parent's timeout state untouched, so a later parent
  approval still prompts.

Approval ids are unique per run execution (`<runId>:<execution>:<counter>`),
and `ApprovalDecisionSink.register` clears a stale decided entry for the same
id. A resumed task's new request therefore cannot be answered `alreadyDecided`
by the sink's 24-hour resolution window.

## Alternatives

- **No timeout at all.** Rejected: an unanswered task approval would keep the
  run in `waitingApproval` forever, and a daemon restart could not tell a
  live request from a dead one. A timeout gives the run a defined state and an
  audit reason.
- **Use the 60-second timeout for every mode.** Rejected: the owner can be away
  from a task for hours, and pausing after one minute would make the task mode
  unusable. The longer window matches the resumable task contract.
- **Pause immediately on timeout without a step boundary.** Rejected: the loop
  must finish or cancel the current call first, and `RunBloc` has no
  `waitingApproval` → `paused` transition. Requesting the pause signal and
  letting the next boundary observe it keeps the state machine valid.
- **Refuse the step and continue the task.** Rejected: continuing after a denied
  write would let the task drift from the owner's intent. Pausing leaves the
  decision to the resumed run.
- **Let every ask time out independently.** Rejected: an N-call step would wait
  N × 24 hours before pausing. The shared abort bounds the wait to one window,
  and it is scoped to the top-level task run so it cannot deny a chat or
  subtask approval that still deserves a prompt.

## Consequences

- A task approval record's deadline is 24 hours out; chat and resident records
  carry 60 seconds. The record and the channel use one timeout source, so they
  cannot drift.
- A multi-call top-level task step is denied after one timeout and pauses at the
  boundary; the remaining calls never reach the owner. Tested with two queued
  asks.
- A chat or resident timeout denies only its own ask; a later approval in the
  same execution still prompts.
- A subtask timeout is only a denial; the parent keeps its own approval state,
  so its later approvals still prompt. This is a deliberate limitation of the
  MVP subtask contract, not a pause.
- Approval ids carry a random execution token, so the journal and the decision
  sink keep old and new executions apart even when a run id is resumed.
- `docs/spec/domain.md` sections 8.8 and 8.10, `docs/spec/task-mode.md` sections
  29 and 29.3, and `docs/spec/storage.md` section 15.1 describe the timeout
  reasons and the pause behavior. ADR-0016's decision text is unchanged; its
  status notes that this ADR refines the timeout policy.

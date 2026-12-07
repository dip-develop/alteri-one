# 29. Task mode (MVP)

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

Task mode owns transcripts ([ADR-0029](../adr/0029-transcript-ownership.md)), the host-call channel ([ADR-0030](../adr/0030-host-call-channel.md)), and the token-usage budget ([ADR-0032](../adr/0032-token-usage-budget.md)). Context compaction is specified in [ADR-0031](../adr/0031-context-compaction.md) and wired into the loop (sections 15.7 and 29.5).

The purpose of this mode is to execute a task to completion. The agent explores code, changes files, runs checks, and can resume after a pause or a crash.

| Property | `chat` | `task` | `resident` |
|---|---|---|---|
| Workspace | no | yes | optional |
| Checkpoints | no | yes | no |
| Pause and resume | no | yes | no |
| Subtasks | no | yes, depth up to 2 | no |
| Default budget | small | large | small |
| Approval when the owner does not answer | refused after 60 s; the run continues | `paused` after the 24 h timeout | refused after 60 s; the run continues |

The approval timeout for an interactive task is 24 hours. When it expires, the task moves to `paused`. An approval is never granted because of a timeout.

## 29.1 Workspace

- A workspace is a root directory and a list of allowed paths inside it. They are set at launch or in the profile and become `RunCapabilities.fsRoots` (section 8.2).
- Every run publishes a host scope for its duration, whether or not it has a workspace (ADR-0048). The root may be absent, as in a chat run. A loaded extension in a run without a workspace keeps its static owner-approved grant and gets no file-system root, so an operation that reaches the file system answers `invalid_path`; the run can narrow a static `host.fs` grant but never widen it.
- Every path is normalized and resolved through symbolic links. A path that leaves the root is rejected. This protects against `..` and against symlinks that point outside.
- Tools of the `workspace` extension (`alteri_one_ext_workspace`):

| Tool | Risk | Behavior |
|---|---|---|
| `workspace__list` | read | lists files in a directory |
| `workspace__read` | read | reads a file; the result is untrusted |
| `workspace__search` | read | searches text; the result is untrusted |
| `workspace__patch` | write | replaces a fragment: `old` → `new`, exactly one occurrence |
| `workspace__write` | write | writes a whole file |
| `workspace__create` | write | creates a new file; never overwrites an existing one |
| `workspace__delete` | destructive | deletes a file |
| `workspace__shell` | destructive | runs a command without a shell (see below) |

- `patch` is the main way to edit files. It requires exactly one match. With zero or several matches, the edit is rejected and the model receives the match count. This keeps the diff readable in an approval prompt and prevents accidental loss of text.

**Commands (`workspace__shell`).**
- The command is passed as argv, never through `sh -c`. Shell metacharacters in arguments (`;`, `&`, `|`, backtick, `$(`, `>`, `<`) are rejected.
- The default risk is `destructive`, which means denied. Shell is disabled unless the profile configures `shell_allowlist`; when configured, only allowlisted argv prefixes run at the host boundary. A profile may define an allowlist of prefixes, for example `["dart", "analyze"]` and `["dart", "test"]`. The run scope grants `host.shell` only when the list is non-empty, so with an empty list the command is refused at the permission check. The host API itself also rejects an empty allowlist, so a direct caller that builds it without the run-scope grant cannot bypass this (defense in depth, [ADR-0042](../adr/0042-empty-shell-allowlist-fail-closed.md)). With a non-empty list, a command whose argv does not start with an allowlisted prefix (an exact, element-wise, case-sensitive match) is rejected as `invalid_request` before any host effect is executed; the agent loop still journals the tool start/failure records. A command that matches still runs with risk `destructive`; the risk downgrade to `write` is post-MVP ([ADR-0053](../adr/0053-shell-risk-downgrade-post-mvp.md); see also [ADR-0030](../adr/0030-host-call-channel.md), [ADR-0039](../adr/0039-shell-allowlist-enforcement.md)).
- The working directory is the workspace root. Execution time is limited by `timeoutMs`, which defaults to `ToolSpec.defaultTimeoutMs` (30 s).

## 29.2 Checkpoints

- Before every action with risk `write` or higher, a checkpoint is created. It records the affected files: their hashes and their contents as artifacts (section 15.6).
- A loaded extension's host effects are journalled and checkpointed under the run that called it, so they appear in the changed-file list and the run's checkpoints like a built-in workspace tool (ADR-0048).
- The checkpoint is written to the journal before the action. It also records the position in the transcript, so that resuming continues from the right point.
- The owner performs the rollback: `alterione runs restore <id> <checkpoint>` or the API with confirmation. The model cannot start a rollback. A rollback is also written to the journal.
- Files above the size threshold are not restored (section 15.6). The owner sees this in the checkpoint list.
- There are no automatic git commits. Changes are visible in checkpoints and in the final report.

**Final report.** A task ends in `completed` with a report text. The list of changed files is built from the journal, not from the model's words. The report includes links to the checkpoints.

## 29.3 Pause, resume, and failure

- States: `running`, `paused`, `waitingApproval`, `interrupted`, `completed`, `failed`, `cancelled`, `budgetExceeded` (section 8.1).
- Pause is triggered by the owner, or by a top-level task approval timeout (section 8.8; ADR-0038). In `paused`, no new calls start. The current call finishes, or it is cancelled on timeout. A running subtask shares the parent run's pause signal and stops at its own next step boundary, so pausing a parent also pauses its subtasks.
- Resume (`resume`) rebuilds the context from the transcript in the journal ([ADR-0029](../adr/0029-transcript-ownership.md)), not from process memory. When the run has a compaction record, the rebuild is the base context, the entries before its `fromSeq`, the summary of the last record, and the entries after its `toSeq` (section 15.7). Entries before `fromSeq` are not covered by the summary and are preserved; a record whose `fromSeq` is below 1, whose `fromSeq` is greater than its `toSeq`, or whose `toSeq` is past the stored transcript is ignored. The task then continues from the last completed step.
- Determinism check: replaying the transcript produces the same context as before the pause, with or without a compaction record.
- A process crash moves the task to `interrupted`. There is no automatic resume: `auto_resume` is parsed into `TaskConfig` but not yet consumed by the run service or the daemon, so an interrupted run always waits for the owner (section 15.3).

## 29.4 Subtasks

- The tool `task__spawn` is built into the core; it is not an extension. The model requests a subtask with a goal and a set of tools.
- Subtask rights are `parent.narrow(requested)`: the intersection. A subtask never receives rights its parent lacks.
- The subtask budget is reserved from the parent's budget and subtracted from it. A subtask cannot spend more than its share.
- Subtask depth is limited to two levels.
- A subtask cannot approve its own actions. The request goes to the owner through the parent's channel, marked as coming from a subtask.
- If a subtask carries taint labels, its result taints the parent.

## 29.5 Budgets and loop

- The effective budget is the profile's `budget`, except that a `task` run whose profile has no explicit `budget` block defaults to `Budget.task()`: 200 steps and 8 hours. An explicit block wins, `chat` and `resident` runs keep the profile budget (default `Budget.standard()`), and `max_tokens` still comes from the profile. The YAML keys are `max_steps`, `max_tokens`, and `max_seconds` (`Budget.maxDuration` in the domain), plus `max_output_tokens` ([ADR-0049](../adr/0049-task-mode-default-budget.md)). A global daily spending limit applies on top (section 14.3).
- Exhausting a budget moves the task to `budgetExceeded`. The workspace and checkpoints remain as they are.
- The loop is the one in section 9, with additions: before each step the state is checked for `paused` and `cancelled`, and after each step the transcript is written.
- Context compaction (section 15.7) runs when the transcript approaches the model's window. The full transcript stays in the journal. It fires at 75 % of the provider-reported window and is off when the provider reports none ([ADR-0031](../adr/0031-context-compaction.md)).

## 29.6 Task tests

The list of tests is in section 23: paths and symlinks, patches, commands without a shell, pause and `kill -9`, subtasks, budgets, and the approval timeout. End-to-end scenario: "fix a failing test" on a small Dart project, with LSP and a checkpoint. The final report and the rollback are verified.

## 29.7 Related sections

- Domain and states: section 8. Transcript storage: section 15.6.
- LSP tools: section 28.2. Workspace extension: section 11.
- API and CLI: section 16 (pause, resume, and checkpoint endpoints) and section 19.

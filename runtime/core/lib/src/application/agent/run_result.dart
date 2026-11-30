// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The outcome of the agent loop (docs/spec/domain.md, section 9).
library;

/// What the agent loop returns when it stops.
///
/// There are three loop outcomes (docs/spec/domain.md, section 9; and the
/// pause point of docs/spec/task-mode.md, section 29.3): the model produced a
/// reply without tool calls, the step budget ran out, or the owner paused the
/// run at a step boundary. Use the dot shorthands at call sites:
/// `.completed(text)`, `.budgetExceeded()`, and `.paused()`.
sealed class RunResult {
  /// Base constructor of the closed result hierarchy.
  const new();

  /// The model answered and requested no tools; see [RunCompleted.text].
  factory completed(String text) = RunCompleted;

  /// The loop used every step in `run.budget.maxSteps` without a final answer.
  factory budgetExceeded() = RunBudgetExceeded;

  /// The owner paused the run; see [RunPaused].
  factory paused() = RunPaused;
}

/// The run finished with a model reply.
final class RunCompleted extends RunResult {
  /// Creates the result for [text].
  const new(this.text);

  /// The reply text of the last model turn; may be empty.
  final String text;
}

/// The run used its whole step budget without producing a final answer.
final class RunBudgetExceeded extends RunResult {
  /// Creates the result.
  const new();
}

/// The owner paused the run at a step boundary (docs/spec/task-mode.md,
/// section 29.3).
///
/// The loop returns this when [PauseSignal.isPaused] is set at the top of a
/// step: the previous step's model call and tool calls have completed, and no
/// new call has started. The run is resumable from the transcript.
final class RunPaused extends RunResult {
  /// Creates the result.
  const new();
}

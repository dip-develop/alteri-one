// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Cooperative pause for a run (docs/spec/task-mode.md, sections 29.3 and
/// 29.5).
///
/// The owner pauses a run through the registry; the agent loop reads
/// [isPaused] at the top of every step and, when it is set, stops before the
/// next model call and reports a paused outcome. The current call therefore
/// finishes (or is cancelled on its own timeout) before the pause takes
/// effect, exactly as section 29.3 requires.
///
/// The signal is a plain mutable flag, like a cancellation token: the registry
/// owns one per run and flips it from `pauseRun`; the loop only reads it. A
/// resumed run gets a cleared signal so it is not paused again on its first
/// step.
final class PauseSignal {
  bool _paused = false;

  /// Whether a pause has been requested and not yet cleared.
  bool get isPaused => _paused;

  /// Requests a pause at the next step boundary.
  void request() => _paused = true;

  /// Clears a requested pause, so a resumed run continues.
  void clear() => _paused = false;
}

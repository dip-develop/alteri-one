// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../../application/agent/checkpoint_recorder.dart';
import '../../application/agent/run_result.dart';
import '../../application/run_host_scope.dart';
import '../../application/run_service.dart';
import '../../application/state_publisher.dart';
import '../../domain/budget.dart';
import '../../domain/cancel_token.dart';
import '../../domain/checkpoint.dart';
import '../../domain/host_effect.dart';
import '../../domain/ids.dart';
import '../../domain/invocation.dart';
import '../../domain/pause_signal.dart';
import '../../domain/policy.dart';
import '../../domain/ports/journal_port.dart';
import '../../domain/profile.dart';
import '../../domain/run.dart';
import '../../domain/run_state.dart';
import '../../domain/transcript.dart';
import '../server/routes.dart';

/// One tracked run: its identity, its cancellation, and its last known state.
final class _RunEntry(
  /// The run this entry tracks.
  final Run run,

  /// When the run was created.
  final DateTime createdAt,
) {
  CancelToken get cancel => run.cancel;
  RunState state = RunState.queued;
  String? result;
  bool finished = false;

  /// The owner's pause signal for this run; `pauseRun` flips it and the loop
  /// observes it at the next step boundary (docs/spec/task-mode.md,
  /// section 29.3).
  final PauseSignal pause = PauseSignal();

  /// The future of the run's execution, set once [RunService.run] is called.
  Future<RunResult>? execution;
}

/// The real [RunResourcePort] over [RunService] and the journal
/// (docs/spec/api.md, section 16.3; docs/plan/M4.md Step 9).
///
/// This is where the Step 5 seam gets its implementation: `createRun` builds a
/// [Run] from the request and the active profile and starts it through
/// [RunService]; the registry tracks every run so `listRuns`, `getRun`, and
/// the lifecycle actions can answer. `cancelRun` cancels the run's
/// [CancelToken], which the loop observes and turns into a `cancelled` finish.
///
/// Pause and resume are backed by the loop's pause point
/// (docs/spec/task-mode.md, section 29.3): `pauseRun` flips the run's
/// [PauseSignal] and drives it to `paused` (the current call finishes, then the
/// loop returns a paused outcome), and `resumeRun` rebuilds the context from the
/// transcript and continues from the last completed step. A paused run is not
/// finished, so a later `resumeRun` can start it again.
final class RunRegistry implements RunResourcePort {
  /// Creates the registry over [service], [journal], and [publisher].
  // The named parameters (`service:`, `journal:`, ...) keep their public names,
  // so they are not initializing formals.
  new({
    required RunService service,
    required JournalPort journal,
    required StatePublisher publisher,
    CheckpointRestorer? restorer,
    RunHostScope Function(RunId runId, String? root)? hostScope,
    // ignore: prefer_initializing_formals
  }) : _service = service,
       // ignore: prefer_initializing_formals
       _journal = journal,
       // ignore: prefer_initializing_formals
       _publisher = publisher,
       // ignore: prefer_initializing_formals
       _restorer = restorer,
       // ignore: prefer_initializing_formals
       _hostScope = hostScope;

  final RunService _service;
  final JournalPort _journal;
  final StatePublisher _publisher;

  /// Restores a checkpoint's files, or `null` when the run cannot be restored
  /// (a daemon without the task checkpoint seam). The owner drives a restore;
  /// the model cannot (docs/spec/task-mode.md, section 29.2).
  final CheckpointRestorer? _restorer;

  /// Builds the per-run host scope a host-call resolves against, or `null`
  /// when no scope builder is wired (a daemon without the task seam).
  ///
  /// The daemon supplies it so a built-in `workspace` tool runs against the
  /// real per-run [HostApi] (root confinement, `HostEffectJournal`,
  /// `StoreCheckpointRecorder`); a `null` builder leaves every host-call
  /// fail-closed.
  final RunHostScope Function(RunId runId, String? root)? _hostScope;

  /// The active profile the runs execute; set by the daemon before the first
  /// `createRun`.
  late Profile profile;

  final Map<String, _RunEntry> _runs = {};
  int _counter = 0;

  /// The futures of the runs that are still executing.
  List<Future<RunResult>> get activeExecutions => [
    for (final entry in _runs.values)
      if (entry.execution case final execution? when !entry.finished) execution,
  ];

  @override
  Future<RunView> createRun(RunCreateRequest request) async {
    final runId = RunId('run-${_counter++}');
    // A `task` profile's workspace root becomes the run's file-system root
    // (docs/spec/task-mode.md, section 29.1); every host path is confined to it.
    final taskConfig = profile.taskConfig;
    final fsRoots = taskConfig == null
        ? const <String>[]
        : <String>[taskConfig.workspace.root];
    // Default `task` keeps the HTTP `POST /v1/runs` path unchanged; a
    // triggered run passes the trigger profile's mode
    // (docs/spikes/m9-triggers-services.md, decision 3).
    final mode = request.mode ?? RunMode.task;
    final run = Run(
      id: runId,
      profile: request.profile,
      mode: mode,
      prompt: request.input,
      budget: _budgetFor(mode),
      capabilities: RunCapabilities(
        profile.tools.toSet(),
        const {},
        fsRoots,
        profile.memory,
      ),
      cancel: CancelToken(),
    );
    final entry = _RunEntry(run, DateTime.now().toUtc());
    _runs[runId.value] = entry;
    final execution = _runInScope(
      run,
      () => _service.run(run, pause: entry.pause),
    );
    entry.execution = execution;
    // The registry observes the outcome to update the tracked state; the error
    // is handled here so an unawaited run never becomes an unhandled async
    // error (the service already published the terminal event).
    unawaited(
      execution.then(
        (result) => _finish(entry, result),
        onError: (Object _) => _finishError(entry, _cancelledOrFailed(run)),
      ),
    );
    return await _viewOf(entry);
  }

  /// The budget of a run in [mode] (docs/spec/domain.md, section 8.3).
  ///
  /// A `task` run whose profile has no explicit `budget` block defaults to
  /// [Budget.task]; an explicit block wins, and `chat`/`resident` keep the
  /// profile budget (ADR-0049).
  Budget _budgetFor(RunMode mode) =>
      mode == RunMode.task && !profile.budgetConfigured
      ? Budget.task()
      : profile.budget;

  @override
  Future<List<RunView>> listRuns({RunState? state, int? limit}) async {
    final views = <RunView>[];
    for (final entry in _runs.values) {
      final view = await _viewOf(entry);
      if (state != null && view.state != state) continue;
      views.add(view);
    }
    if (limit != null && views.length > limit) {
      return views.sublist(0, limit);
    }
    return views;
  }

  @override
  Future<RunView?> getRun(String id) async {
    final entry = _runs[id];
    return entry == null ? null : await _viewOf(entry);
  }

  @override
  Future<TranscriptView?> getTranscript(String id) async {
    final entry = _runs[id];
    if (entry == null) return null;
    List<TranscriptEntry> entries;
    try {
      entries = await _journal.transcriptForRun(entry.run.id);
    } on Object {
      // The transcript is a projection, not a gate: a store that cannot be
      // read yields an empty transcript rather than failing the request.
      entries = const [];
    }
    return TranscriptView.fromEntries(entry.run.id, entries);
  }

  @override
  Future<List<CheckpointView>?> getCheckpoints(String id) async {
    final entry = _runs[id];
    if (entry == null) return null;
    List<Checkpoint> checkpoints;
    try {
      checkpoints = await _journal.checkpointsForRun(entry.run.id);
    } on Object {
      // The checkpoint list is a projection, not a gate: a store that cannot
      // be read yields an empty list rather than failing the request.
      checkpoints = const [];
    }
    return [for (final cp in checkpoints) CheckpointView.fromCheckpoint(cp)];
  }

  @override
  Future<RunActionResult> restoreRun(String id, String checkpointId) async {
    final entry = _runs[id];
    if (entry == null) return const RunActionNotFound();
    final Checkpoint? checkpoint;
    try {
      checkpoint = await _journal.checkpointById(entry.run.id, checkpointId);
    } on Object {
      return const RunActionNotFound();
    }
    if (checkpoint == null) return const RunActionNotFound();
    final restorer = _restorer;
    if (restorer == null) {
      return const RunActionConflict('restore is not available');
    }
    // Invariant 5 and section 29.2: a rollback is written to the journal before
    // any file changes. A failure here aborts the restore (fail-closed).
    try {
      await _journalRestore(entry.run.id, checkpoint);
    } on Object {
      return const RunActionConflict('journal unavailable');
    }
    final outcome = await restorer.restore(checkpoint);
    return switch (outcome) {
      CheckpointRestored() => RunActionApplied(await _viewOf(entry)),
      CheckpointNotRestorable(:final path) => RunActionConflict(
        'checkpoint has a file that is not restorable: $path',
      ),
      CheckpointRestoreFailed(:final path) => RunActionConflict(
        'checkpoint artifact is missing: $path',
      ),
    };
  }

  @override
  Future<RunActionResult> cancelRun(String id) async {
    final entry = _runs[id];
    if (entry == null) return const RunActionNotFound();
    if (_isTerminal(entry.state)) {
      return RunActionConflict('run $id is already ${entry.state.name}');
    }
    entry.cancel.cancel();
    // The loop observes the token and finishes `cancelled`; reflect it at once
    // so a client that reads the run back before the loop unwinds still sees
    // the cancellation requested.
    if (entry.state != RunState.cancelled) {
      entry.state = RunState.cancelled;
    }
    return RunActionApplied(await _viewOf(entry));
  }

  @override
  Future<RunActionResult> pauseRun(String id) async {
    final entry = _runs[id];
    if (entry == null) return const RunActionNotFound();
    if (_isTerminal(entry.state)) {
      return RunActionConflict('run $id is already ${entry.state.name}');
    }
    if (entry.state == RunState.paused) {
      return RunActionConflict('run $id is already paused');
    }
    // The loop observes the signal at the next step boundary and returns a
    // paused outcome; reflect the request at once so a client that reads the
    // run back before the loop unwinds still sees the pause. `_finish` then
    // confirms `paused` when the loop returns.
    entry.pause.request();
    entry.state = RunState.paused;
    return RunActionApplied(await _viewOf(entry));
  }

  @override
  Future<RunActionResult> resumeRun(String id) async {
    final entry = _runs[id];
    if (entry == null) return const RunActionNotFound();
    if (entry.state != RunState.paused) {
      return RunActionConflict('run $id is not paused');
    }
    // A pause is observed only at the next step boundary, so the prior
    // execution may still be unwinding when resume arrives. Await it *before*
    // clearing the signal: clearing first would let the first loop run on
    // instead of returning its paused outcome, so two loops would execute the
    // same run concurrently. The prior loop sees the still-set signal, returns
    // `RunPaused`, and only then does the resumed loop start.
    final prior = entry.execution;
    if (prior != null) {
      try {
        await prior;
      } on Object {
        // The prior outcome is already recorded by the observer attached in
        // `createRun`; a resume must not replace it.
      }
    }
    // The prior loop may have reached a terminal state while we waited (for
    // example a failure on the step that was running when the pause arrived);
    // only a run that is still paused is resumable.
    if (entry.state != RunState.paused) {
      return RunActionConflict('run $id is not paused');
    }
    // A fresh, cleared signal: the resumed run must not be paused again on its
    // first step. The context is rebuilt from the transcript inside the
    // service, not from this process's memory (section 29.3).
    entry.pause.clear();
    entry.finished = false;
    entry.state = RunState.running;
    final execution = _runInScope(
      entry.run,
      () => _service.resume(entry.run, pause: entry.pause),
    );
    entry.execution = execution;
    // Observe the resumed execution exactly as `createRun` observes the first
    // one, so a terminal outcome updates the tracked state and a second pause
    // is possible.
    unawaited(
      execution.then(
        (result) => _finish(entry, result),
        onError: (Object _) =>
            _finishError(entry, _cancelledOrFailed(entry.run)),
      ),
    );
    return RunActionApplied(await _viewOf(entry));
  }

  /// Marks every run that is still unfinished as [RunState.interrupted] and
  /// journals and publishes a `run.finished` for it (section 18.2, step 3).
  ///
  /// Called by the daemon during shutdown for the runs that did not finish
  /// within the shutdown timeout. A run that already reached a terminal state
  /// is left untouched.
  Future<void> markUnfinishedInterrupted() async {
    for (final entry in _runs.values) {
      if (entry.finished || _isTerminal(entry.state)) continue;
      entry.state = RunState.interrupted;
      await _journalInterrupted(entry);
    }
  }

  Future<void> _journalInterrupted(_RunEntry entry) async {
    final seq = await _journal.runFinished(
      entry.run.id,
      RunState.interrupted.name,
      null,
    );
    _publisher.publish(
      StateTopic.runs,
      RunFinished(
        at: DateTime.now().toUtc(),
        seq: seq,
        runId: entry.run.id.value,
        state: RunState.interrupted.name,
      ),
    );
  }

  /// Journals a host-effect record for each file the rollback will write,
  /// before the writer runs (invariant 5; section 29.2). A failure propagates
  /// so the restore never starts (fail-closed).
  Future<void> _journalRestore(RunId runId, Checkpoint checkpoint) async {
    for (final file in checkpoint.files) {
      await _journal.appendHostEffect(
        runId,
        HostEffectOp.write,
        file.path,
        Risk.write,
        beforeHash: file.sha256,
      );
    }
  }

  /// Runs [body] inside the run's host scope when a scope builder is wired, so
  /// a host-call resolves the real per-run [HostApi] (ADR-0030). The root comes
  /// from the run's `fsRoots` capability, not from the profile: an empty list
  /// gives a scope with no root (a chat run). A `null` builder leaves the body
  /// unwrapped (fail-closed).
  Future<RunResult> _runInScope(Run run, Future<RunResult> Function() body) {
    final builder = _hostScope;
    if (builder == null) return body();
    final roots = run.capabilities.fsRoots;
    final root = roots.isEmpty ? null : roots.first;
    return RunHostScope.run(scope: builder(run.id, root), body: body);
  }

  void _finish(_RunEntry entry, RunResult result) {
    if (entry.finished) return;
    entry.finished = true;
    entry.state = _stateOf(result);
    if (result case RunCompleted(:final text)) entry.result = text;
  }

  void _finishError(_RunEntry entry, RunState state) {
    if (entry.finished) return;
    entry.finished = true;
    entry.state = state;
  }

  RunState _cancelledOrFailed(Run run) =>
      run.cancel.isCancelled ? RunState.cancelled : RunState.failed;

  RunState _stateOf(RunResult result) => switch (result) {
    RunCompleted() => RunState.completed,
    RunBudgetExceeded() => RunState.budgetExceeded,
    RunPaused() => RunState.paused,
  };

  Future<RunView> _viewOf(_RunEntry entry) async {
    final steps = await _stepsOf(entry.run.id);
    return RunView(
      id: entry.run.id.value,
      profile: entry.run.profile,
      state: entry.state,
      createdAt: entry.createdAt,
      result: entry.result,
      steps: steps,
      changedFiles: await _changedFilesOf(entry.run.id),
    );
  }

  /// The files the run changed, built from the journal's host-effect records
  /// (docs/spec/task-mode.md, section 29.2), not from the model's words.
  ///
  /// A write, create, or delete mutates a file; a `shell` record does not name
  /// a file, so it is excluded. The paths are distinct and in first-seen order.
  /// A journal read failure yields an empty list: the list is a projection, not
  /// a gate.
  Future<List<String>> _changedFilesOf(RunId runId) async {
    try {
      return changedFilesFromEffects(await _journal.hostEffectsForRun(runId));
    } on Object {
      return const [];
    }
  }

  Future<int> _stepsOf(RunId runId) async {
    try {
      final calls = await _journal.modelCallsForRun(runId);
      return calls
          .where((call) => call.status == InvocationStatus.succeeded)
          .length;
    } on Object {
      return 0;
    }
  }

  static bool _isTerminal(RunState state) => switch (state) {
    RunState.completed ||
    RunState.failed ||
    RunState.cancelled ||
    RunState.budgetExceeded ||
    RunState.interrupted => true,
    _ => false,
  };
}

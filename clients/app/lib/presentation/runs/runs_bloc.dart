// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/app_event_bus.dart';
import '../../data/runs_repository.dart';
import '../../domain/app_event.dart';
import '../../domain/checkpoint_info.dart';
import '../../domain/run_action_error.dart';
import '../../domain/run_info.dart';

/// Inputs the runs pane sends to [RunsBloc].
sealed class RunsEvent {
  /// Creates a runs input event.
  const new();
}

/// Loads the run list from REST.
final class RunsLoadRequested extends RunsEvent {
  /// Creates the load request.
  const new();
}

/// Filters the run list by [state]; `null` shows every state.
final class RunsFilterChanged extends RunsEvent {
  /// Creates the filter request.
  const new(this.filter);

  /// The run-state name to filter by, or `null` for all states.
  final String? filter;
}

/// Starts a run with [profile] and [input].
final class RunsStartRequested extends RunsEvent {
  /// Creates the start request.
  const new({required this.profile, required this.input});

  /// The profile to run.
  final String profile;

  /// The owner's input.
  final String input;
}

/// Selects the run [runId] in the detail pane.
final class RunsSelected extends RunsEvent {
  /// Creates the select request.
  const new({required this.runId});

  /// The run to select.
  final String runId;
}

/// Pauses the run [runId].
final class RunPauseRequested extends RunsEvent {
  /// Creates the pause request.
  const new({required this.runId});

  /// The run to pause.
  final String runId;
}

/// Resumes the run [runId].
final class RunResumeRequested extends RunsEvent {
  /// Creates the resume request.
  const new({required this.runId});

  /// The run to resume.
  final String runId;
}

/// Cancels the run [runId].
final class RunCancelRequested extends RunsEvent {
  /// Creates the cancel request.
  const new({required this.runId});

  /// The run to cancel.
  final String runId;
}

/// Loads the checkpoints of run [runId].
final class CheckpointsLoadRequested extends RunsEvent {
  /// Creates the checkpoints load request.
  const new({required this.runId});

  /// The run whose checkpoints are loaded.
  final String runId;
}

/// Restores checkpoint [checkpointId] of run [runId].
///
/// [confirmed] is the owner's explicit confirmation; a request without it
/// never reaches the daemon.
final class CheckpointRestoreRequested extends RunsEvent {
  /// Creates the restore request.
  const new({
    required this.runId,
    required this.checkpointId,
    this.confirmed = false,
  });

  /// The run whose checkpoint is restored.
  final String runId;

  /// The checkpoint to restore.
  final String checkpointId;

  /// Whether the owner confirmed the rollback.
  final bool confirmed;
}

/// An [AppEvent] arrived from the connection layer over the bus.
final class RunsAppEventReceived extends RunsEvent {
  /// Creates the event wrapper.
  const new(this.event);

  /// The mapped event.
  final AppEvent event;
}

/// A run lifecycle action the bloc is executing.
enum RunAction {
  /// `POST /v1/runs/{id}:pause`.
  pause,

  /// `POST /v1/runs/{id}:resume`.
  resume,

  /// `POST /v1/runs/{id}:cancel`.
  cancel,

  /// `POST /v1/runs/{id}/checkpoints/{cid}:restore`.
  restore,
}

/// The state the runs pane renders.
final class RunsState {
  /// Creates a runs state.
  const new({
    this.runs = const <RunInfo>[],
    this.selected,
    this.filter,
    this.starting = false,
    this.loading = false,
    this.pendingAction,
    this.error,
    this.checkpoints = const <CheckpointInfo>[],
    this.checkpointsLoading = false,
    this.checkpointsError,
  });

  /// All runs known to the pane, newest first.
  final List<RunInfo> runs;

  /// The run shown in the detail pane.
  final RunInfo? selected;

  /// The state filter, or `null` when every state is shown.
  final String? filter;

  /// Whether a start request is in flight; the Run button is disabled while
  /// true.
  final bool starting;

  /// Whether the list is being loaded or reloaded.
  final bool loading;

  /// The lifecycle action in flight, or `null` when none is.
  final RunAction? pendingAction;

  /// A list, start, action, or restore failure, cleared on the next successful
  /// action.
  final String? error;

  /// The selected run's checkpoints, oldest first.
  final List<CheckpointInfo> checkpoints;

  /// Whether the checkpoints are being loaded.
  final bool checkpointsLoading;

  /// A checkpoints load failure.
  final String? checkpointsError;

  /// Returns a copy with the given fields replaced.
  RunsState copyWith({
    List<RunInfo>? runs,
    Object? selected = _unset,
    Object? filter = _unset,
    bool? starting,
    bool? loading,
    Object? pendingAction = _unset,
    Object? error = _unset,
    List<CheckpointInfo>? checkpoints,
    bool? checkpointsLoading,
    Object? checkpointsError = _unset,
  }) => RunsState(
    runs: runs ?? this.runs,
    selected: identical(selected, _unset)
        ? this.selected
        : selected as RunInfo?,
    filter: identical(filter, _unset) ? this.filter : filter as String?,
    starting: starting ?? this.starting,
    loading: loading ?? this.loading,
    pendingAction: identical(pendingAction, _unset)
        ? this.pendingAction
        : pendingAction as RunAction?,
    error: identical(error, _unset) ? this.error : error as String?,
    checkpoints: checkpoints ?? this.checkpoints,
    checkpointsLoading: checkpointsLoading ?? this.checkpointsLoading,
    checkpointsError: identical(checkpointsError, _unset)
        ? this.checkpointsError
        : checkpointsError as String?,
  );

  static const Object _unset = Object();
}

/// Lists runs, starts runs, keeps the selected run, runs its lifecycle
/// actions, loads and restores its checkpoints, and folds in live events from
/// [AppEventBus] (docs/spec/clients-cli.md, section 20).
@lazySingleton
final class RunsBloc extends Bloc<RunsEvent, RunsState> {
  /// Creates the bloc over [repository] and subscribes to [bus].
  new(this._repository, AppEventBus bus) : super(const RunsState()) {
    on<RunsLoadRequested>(_onLoad);
    on<RunsFilterChanged>(_onFilter);
    on<RunsStartRequested>(_onStart);
    on<RunsSelected>(_onSelect);
    on<RunPauseRequested>(_onPause);
    on<RunResumeRequested>(_onResume);
    on<RunCancelRequested>(_onCancel);
    on<CheckpointsLoadRequested>(_onCheckpointsLoad);
    on<CheckpointRestoreRequested>(_onRestore);
    on<RunsAppEventReceived>(_onAppEvent);
    _busSubscription = bus.events.listen(
      (AppEvent event) => add(RunsAppEventReceived(event)),
    );
  }

  final RunsRepository _repository;
  late final StreamSubscription<AppEvent> _busSubscription;

  Future<void> _onLoad(RunsLoadRequested event, Emitter<RunsState> emit) async {
    emit(state.copyWith(loading: true, error: null));
    await _reload(emit);
  }

  Future<void> _onFilter(
    RunsFilterChanged event,
    Emitter<RunsState> emit,
  ) async {
    if (event.filter == state.filter) return;
    emit(state.copyWith(filter: event.filter, loading: true, error: null));
    await _reload(emit);
  }

  Future<void> _reload(Emitter<RunsState> emit) async {
    try {
      final List<RunInfo> runs = await _list(state.filter);
      emit(state.copyWith(runs: runs, loading: false, error: null));
    } on Object catch (error) {
      emit(state.copyWith(loading: false, error: '$error'));
    }
  }

  Future<List<RunInfo>> _list(String? filter) => filter == null
      ? _repository.listRuns()
      : _repository.listRuns(state: filter);

  Future<void> _onStart(
    RunsStartRequested event,
    Emitter<RunsState> emit,
  ) async {
    final String input = event.input.trim();
    if (input.isEmpty) return;
    emit(state.copyWith(starting: true, error: null));
    try {
      final String id = await _repository.createRun(
        profile: event.profile,
        input: input,
      );
      final RunInfo run = await _repository.getRun(id);
      emit(
        state.copyWith(
          starting: false,
          runs: <RunInfo>[run, ...state.runs],
          selected: run,
          checkpoints: const <CheckpointInfo>[],
          checkpointsError: null,
          error: null,
        ),
      );
    } on Object catch (error) {
      emit(state.copyWith(starting: false, error: '$error'));
    }
  }

  void _onSelect(RunsSelected event, Emitter<RunsState> emit) {
    final RunInfo? run = _find(event.runId);
    if (run == null) return;
    final bool switching = state.selected?.id != run.id;
    emit(
      state.copyWith(
        selected: run,
        error: switching ? null : state.error,
        pendingAction: switching ? null : state.pendingAction,
        checkpoints: switching ? const <CheckpointInfo>[] : state.checkpoints,
        checkpointsLoading: switching ? false : state.checkpointsLoading,
        checkpointsError: switching ? null : state.checkpointsError,
      ),
    );
  }

  Future<void> _onPause(RunPauseRequested event, Emitter<RunsState> emit) =>
      _onLifecycle(RunAction.pause, event.runId, _repository.pauseRun, emit);

  Future<void> _onResume(RunResumeRequested event, Emitter<RunsState> emit) =>
      _onLifecycle(RunAction.resume, event.runId, _repository.resumeRun, emit);

  Future<void> _onCancel(RunCancelRequested event, Emitter<RunsState> emit) =>
      _onLifecycle(RunAction.cancel, event.runId, _repository.cancelRun, emit);

  Future<void> _onLifecycle(
    RunAction action,
    String runId,
    Future<RunInfo> Function(String id) call,
    Emitter<RunsState> emit,
  ) async {
    if (state.pendingAction != null) return;
    emit(state.copyWith(pendingAction: action, error: null));
    try {
      final RunInfo run = await call(runId);
      _replace(emit, run, clearPendingAction: true, error: null);
    } on RunNotAllowedError {
      emit(
        state.copyWith(pendingAction: null, error: 'not allowed in this state'),
      );
      await _refetch(emit);
    } on RunActionError catch (error) {
      emit(state.copyWith(pendingAction: null, error: error.message));
    } on Object catch (error) {
      emit(state.copyWith(pendingAction: null, error: '$error'));
    }
  }

  Future<void> _onCheckpointsLoad(
    CheckpointsLoadRequested event,
    Emitter<RunsState> emit,
  ) async {
    if (state.checkpointsLoading) return;
    emit(state.copyWith(checkpointsLoading: true, checkpointsError: null));
    try {
      final List<CheckpointInfo> checkpoints = await _repository.getCheckpoints(
        event.runId,
      );
      if (state.selected?.id != event.runId) return;
      emit(
        state.copyWith(
          checkpoints: checkpoints,
          checkpointsLoading: false,
          checkpointsError: null,
        ),
      );
    } on Object catch (error) {
      if (state.selected?.id != event.runId) return;
      emit(
        state.copyWith(checkpointsLoading: false, checkpointsError: '$error'),
      );
    }
  }

  Future<void> _onRestore(
    CheckpointRestoreRequested event,
    Emitter<RunsState> emit,
  ) async {
    if (!event.confirmed) return;
    final CheckpointInfo? checkpoint = _checkpoint(event.checkpointId);
    if (checkpoint == null || !checkpoint.restorable) {
      emit(state.copyWith(error: 'this checkpoint cannot be restored'));
      return;
    }
    if (state.pendingAction != null) return;
    emit(state.copyWith(pendingAction: RunAction.restore, error: null));
    try {
      final RunInfo run = await _repository.restoreCheckpoint(
        event.runId,
        event.checkpointId,
      );
      _replace(emit, run, clearPendingAction: true, error: null);
    } on RunNotAllowedError {
      emit(
        state.copyWith(pendingAction: null, error: 'not allowed in this state'),
      );
      await _refetch(emit);
    } on RunActionError catch (error) {
      emit(state.copyWith(pendingAction: null, error: error.message));
    } on Object catch (error) {
      emit(state.copyWith(pendingAction: null, error: '$error'));
    }
  }

  Future<void> _refetch(Emitter<RunsState> emit) async {
    try {
      final List<RunInfo> runs = await _list(state.filter);
      RunInfo? selected = state.selected;
      if (selected != null) {
        try {
          selected = await _repository.getRun(selected.id);
        } on Object {
          // Keep the stale detail rather than hide the conflict message.
        }
      }
      emit(state.copyWith(runs: runs, selected: selected));
    } on Object {
      // The conflict message is already emitted; a failed refetch must not hide
      // it.
    }
  }

  void _onAppEvent(RunsAppEventReceived received, Emitter<RunsState> emit) {
    final AppEvent event = received.event;
    switch (event) {
      case RunStartedEvent():
        final RunInfo? existing = _find(event.runId);
        final RunInfo run =
            (existing ??
                    RunInfo(
                      id: event.runId,
                      profile: event.profile,
                      state: 'running',
                    ))
                .copyWith(state: 'running');
        _replace(emit, run, error: state.error);
      case RunFinishedEvent():
        final RunInfo? existing = _find(event.runId);
        final RunInfo base =
            existing ??
            RunInfo(id: event.runId, profile: 'unknown', state: event.state);
        final RunInfo run = base.copyWith(
          state: event.state,
          result: event.result,
        );
        final bool failed = event.state == 'failed';
        _replace(
          emit,
          run,
          error: failed ? 'run ${event.runId} failed' : state.error,
        );
      default:
        break;
    }
  }

  void _replace(
    Emitter<RunsState> emit,
    RunInfo run, {
    bool clearPendingAction = false,
    required String? error,
  }) {
    final List<RunInfo> runs = <RunInfo>[...state.runs];
    var replaced = false;
    for (var index = 0; index < runs.length; index++) {
      if (runs[index].id == run.id) {
        runs[index] = run;
        replaced = true;
        break;
      }
    }
    if (!replaced) runs.insert(0, run);
    emit(
      state.copyWith(
        runs: runs,
        selected: state.selected?.id == run.id ? run : state.selected,
        pendingAction: clearPendingAction ? null : state.pendingAction,
        error: error,
      ),
    );
  }

  CheckpointInfo? _checkpoint(String checkpointId) {
    for (final CheckpointInfo checkpoint in state.checkpoints) {
      if (checkpoint.id == checkpointId) return checkpoint;
    }
    return null;
  }

  RunInfo? _find(String id) {
    for (final RunInfo run in state.runs) {
      if (run.id == id) return run;
    }
    return null;
  }

  @override
  Future<void> close() async {
    await _busSubscription.cancel();
    await super.close();
  }
}

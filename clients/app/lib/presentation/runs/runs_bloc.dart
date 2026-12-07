// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/app_event_bus.dart';
import '../../data/runs_repository.dart';
import '../../domain/app_event.dart';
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

/// An [AppEvent] arrived from the connection layer over the bus.
final class RunsAppEventReceived extends RunsEvent {
  /// Creates the event wrapper.
  const new(this.event);

  /// The mapped event.
  final AppEvent event;
}

/// The state the runs pane renders.
final class RunsState {
  /// Creates a runs state.
  const new({
    this.runs = const <RunInfo>[],
    this.selected,
    this.starting = false,
    this.error,
  });

  /// All runs known to the pane, newest first.
  final List<RunInfo> runs;

  /// The run shown in the detail pane.
  final RunInfo? selected;

  /// Whether a start request is in flight; the Run button is disabled while true.
  final bool starting;

  /// A start or load failure, cleared on the next successful action.
  final String? error;

  /// Returns a copy with the given fields replaced.
  RunsState copyWith({
    List<RunInfo>? runs,
    RunInfo? selected,
    bool? starting,
    Object? error = _unset,
  }) => RunsState(
    runs: runs ?? this.runs,
    selected: selected ?? this.selected,
    starting: starting ?? this.starting,
    error: identical(error, _unset) ? this.error : error as String?,
  );

  static const Object _unset = Object();
}

/// Lists runs, starts runs, keeps the selected run, and folds in live events
/// from [AppEventBus] (docs/spec/clients-cli.md, section 20).
@lazySingleton
final class RunsBloc extends Bloc<RunsEvent, RunsState> {
  /// Creates the bloc over [repository] and subscribes to [bus].
  new(this._repository, AppEventBus bus) : super(const RunsState()) {
    on<RunsLoadRequested>(_onLoad);
    on<RunsStartRequested>(_onStart);
    on<RunsSelected>(_onSelect);
    on<RunsAppEventReceived>(_onAppEvent);
    _busSubscription = bus.events.listen(
      (AppEvent event) => add(RunsAppEventReceived(event)),
    );
  }

  final RunsRepository _repository;
  late final StreamSubscription<AppEvent> _busSubscription;

  Future<void> _onLoad(RunsLoadRequested event, Emitter<RunsState> emit) async {
    try {
      final List<RunInfo> runs = await _repository.listRuns();
      emit(state.copyWith(runs: runs, error: null));
    } on Object catch (error) {
      emit(state.copyWith(error: '$error'));
    }
  }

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
          error: null,
        ),
      );
    } on Object catch (error) {
      emit(state.copyWith(starting: false, error: '$error'));
    }
  }

  void _onSelect(RunsSelected event, Emitter<RunsState> emit) {
    final RunInfo? run = _find(event.runId);
    if (run != null) emit(state.copyWith(selected: run));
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
      RunsState(
        runs: runs,
        selected: state.selected?.id == run.id ? run : state.selected,
        starting: state.starting,
        error: error,
      ),
    );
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

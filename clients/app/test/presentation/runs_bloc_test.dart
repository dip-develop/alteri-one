// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/runs_repository.dart';
import 'package:alteri_one_app/domain/app_event.dart';
import 'package:alteri_one_app/domain/checkpoint_info.dart';
import 'package:alteri_one_app/domain/run_action_error.dart';
import 'package:alteri_one_app/domain/run_info.dart';
import 'package:alteri_one_app/presentation/runs/runs_bloc.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockRunsRepository extends Mock implements RunsRepository {}

void main() {
  final DateTime at = DateTime.utc(2026, 12, 7);
  const RunInfo running = RunInfo(
    id: 'run-1',
    profile: 'assistant',
    state: 'running',
  );
  const RunInfo paused = RunInfo(
    id: 'run-1',
    profile: 'assistant',
    state: 'paused',
  );
  const RunInfo cancelled = RunInfo(
    id: 'run-1',
    profile: 'assistant',
    state: 'cancelled',
  );
  final CheckpointInfo restorableCheckpoint = CheckpointInfo(
    id: 'cp-1',
    files: const <CheckpointFileInfo>[
      CheckpointFileInfo(path: 'lib/a.dart', sha256: 'aa', restorable: true),
    ],
    transcriptSeq: 2,
    at: at,
  );
  final CheckpointInfo blockedCheckpoint = CheckpointInfo(
    id: 'cp-2',
    files: const <CheckpointFileInfo>[
      CheckpointFileInfo(
        path: 'lib/big.bin',
        sha256: 'bb',
        restorable: false,
        marker: 'not restorable',
      ),
    ],
    transcriptSeq: 4,
    at: at,
  );

  late _MockRunsRepository repository;
  late AppEventBus bus;

  setUp(() {
    repository = _MockRunsRepository();
    bus = AppEventBus();
  });

  tearDown(() => bus.close());

  blocTest<RunsBloc, RunsState>(
    'start creates a run and shows it as running',
    build: () {
      when(
        () => repository.createRun(
          profile: any(named: 'profile'),
          input: any(named: 'input'),
        ),
      ).thenAnswer((_) async => 'run-1');
      when(() => repository.getRun('run-1')).thenAnswer((_) async => running);
      return RunsBloc(repository, bus);
    },
    act: (RunsBloc bloc) => bloc.add(
      const RunsStartRequested(profile: 'assistant', input: 'hello'),
    ),
    expect: () => <Matcher>[
      isA<RunsState>().having((s) => s.starting, 'starting', isTrue),
      isA<RunsState>()
          .having((s) => s.starting, 'starting', isFalse)
          .having((s) => s.selected?.state, 'selected state', 'running')
          .having((s) => s.runs, 'runs', hasLength(1)),
    ],
    verify: (_) {
      verify(() => repository.createRun(profile: 'assistant', input: 'hello'))
          .called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'a RunFinished event completes the run with its result',
    build: () => RunsBloc(repository, bus),
    seed: () => const RunsState(runs: <RunInfo>[running], selected: running),
    act: (RunsBloc bloc) async {
      bus.add(
        RunFinishedEvent(
          at: at,
          runId: 'run-1',
          state: 'completed',
          result: 'done',
        ),
      );
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<RunsState>()
          .having((s) => s.selected?.state, 'state', 'completed')
          .having((s) => s.selected?.result, 'result', 'done')
          .having((s) => s.error, 'error', isNull),
    ],
  );

  blocTest<RunsBloc, RunsState>(
    'a failed run sets the error',
    build: () => RunsBloc(repository, bus),
    seed: () => const RunsState(runs: <RunInfo>[running], selected: running),
    act: (RunsBloc bloc) async {
      bus.add(RunFinishedEvent(at: at, runId: 'run-1', state: 'failed'));
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<RunsState>()
          .having((s) => s.selected?.state, 'state', 'failed')
          .having((s) => s.error, 'error', isNotNull),
    ],
  );

  blocTest<RunsBloc, RunsState>(
    'load success shows the run list',
    build: () {
      when(() => repository.listRuns())
          .thenAnswer((_) async => <RunInfo>[running]);
      return RunsBloc(repository, bus);
    },
    act: (RunsBloc bloc) => bloc.add(const RunsLoadRequested()),
    expect: () => <Matcher>[
      isA<RunsState>().having((s) => s.loading, 'loading', isTrue),
      isA<RunsState>()
          .having((s) => s.runs, 'runs', hasLength(1))
          .having((s) => s.loading, 'loading', isFalse)
          .having((s) => s.error, 'error', isNull),
    ],
  );

  blocTest<RunsBloc, RunsState>(
    'load failure reports an error',
    build: () {
      when(() => repository.listRuns()).thenThrow(Exception('daemon down'));
      return RunsBloc(repository, bus);
    },
    act: (RunsBloc bloc) => bloc.add(const RunsLoadRequested()),
    expect: () => <Matcher>[
      isA<RunsState>().having((s) => s.loading, 'loading', isTrue),
      isA<RunsState>()
          .having((s) => s.loading, 'loading', isFalse)
          .having((s) => s.error, 'error', isNotNull),
    ],
  );

  blocTest<RunsBloc, RunsState>(
    'a RunStarted event keeps the steps of a known run',
    build: () => RunsBloc(repository, bus),
    seed: () => const RunsState(
      runs: <RunInfo>[
        RunInfo(
          id: 'run-1',
          profile: 'assistant',
          state: 'queued',
          steps: 3,
          changedFiles: <String>['lib/a.dart'],
        ),
      ],
      selected: RunInfo(
        id: 'run-1',
        profile: 'assistant',
        state: 'queued',
        steps: 3,
        changedFiles: <String>['lib/a.dart'],
      ),
    ),
    act: (RunsBloc bloc) async {
      bus.add(RunStartedEvent(at: at, runId: 'run-1', profile: 'assistant'));
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<RunsState>()
          .having((s) => s.selected?.state, 'state', 'running')
          .having((s) => s.selected?.steps, 'steps', 3)
          .having(
            (s) => s.selected?.changedFiles,
            'changed files',
            contains('lib/a.dart'),
          ),
    ],
  );

  blocTest<RunsBloc, RunsState>(
    'an empty input never calls the repository',
    build: () => RunsBloc(repository, bus),
    act: (RunsBloc bloc) =>
        bloc.add(const RunsStartRequested(profile: 'assistant', input: '   ')),
    expect: () => <RunsState>[],
    verify: (_) {
      verifyNever(
        () => repository.createRun(
          profile: any(named: 'profile'),
          input: any(named: 'input'),
        ),
      );
    },
  );

  blocTest<RunsBloc, RunsState>(
    'filter reloads the list with the selected state',
    build: () {
      when(() => repository.listRuns(state: 'paused'))
          .thenAnswer((_) async => <RunInfo>[paused]);
      return RunsBloc(repository, bus);
    },
    act: (RunsBloc bloc) => bloc.add(const RunsFilterChanged('paused')),
    expect: () => <Matcher>[
      isA<RunsState>()
          .having((s) => s.filter, 'filter', 'paused')
          .having((s) => s.loading, 'loading', isTrue),
      isA<RunsState>()
          .having((s) => s.filter, 'filter', 'paused')
          .having((s) => s.loading, 'loading', isFalse)
          .having((s) => s.runs, 'runs', hasLength(1)),
    ],
    verify: (_) {
      verify(() => repository.listRuns(state: 'paused')).called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'pause updates the selected run',
    build: () {
      when(() => repository.pauseRun('run-1')).thenAnswer((_) async => paused);
      return RunsBloc(repository, bus);
    },
    seed: () => const RunsState(runs: <RunInfo>[running], selected: running),
    act: (RunsBloc bloc) => bloc.add(const RunPauseRequested(runId: 'run-1')),
    expect: () => <Matcher>[
      isA<RunsState>().having(
        (s) => s.pendingAction,
        'pending',
        RunAction.pause,
      ),
      isA<RunsState>()
          .having((s) => s.pendingAction, 'pending', isNull)
          .having((s) => s.selected?.state, 'state', 'paused'),
    ],
    verify: (_) {
      verify(() => repository.pauseRun('run-1')).called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'resume updates the selected run',
    build: () {
      when(() => repository.resumeRun('run-1'))
          .thenAnswer((_) async => running);
      return RunsBloc(repository, bus);
    },
    seed: () => const RunsState(runs: <RunInfo>[paused], selected: paused),
    act: (RunsBloc bloc) => bloc.add(const RunResumeRequested(runId: 'run-1')),
    expect: () => <Matcher>[
      isA<RunsState>().having(
        (s) => s.pendingAction,
        'pending',
        RunAction.resume,
      ),
      isA<RunsState>()
          .having((s) => s.pendingAction, 'pending', isNull)
          .having((s) => s.selected?.state, 'state', 'running'),
    ],
    verify: (_) {
      verify(() => repository.resumeRun('run-1')).called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'cancel updates the selected run',
    build: () {
      when(() => repository.cancelRun('run-1'))
          .thenAnswer((_) async => cancelled);
      return RunsBloc(repository, bus);
    },
    seed: () => const RunsState(runs: <RunInfo>[running], selected: running),
    act: (RunsBloc bloc) => bloc.add(const RunCancelRequested(runId: 'run-1')),
    expect: () => <Matcher>[
      isA<RunsState>().having(
        (s) => s.pendingAction,
        'pending',
        RunAction.cancel,
      ),
      isA<RunsState>()
          .having((s) => s.pendingAction, 'pending', isNull)
          .having((s) => s.selected?.state, 'state', 'cancelled'),
    ],
    verify: (_) {
      verify(() => repository.cancelRun('run-1')).called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'a 409 action conflict reports not allowed and refetches',
    build: () {
      when(() => repository.pauseRun('run-1'))
          .thenThrow(const RunNotAllowedError());
      when(() => repository.listRuns())
          .thenAnswer((_) async => <RunInfo>[running]);
      when(() => repository.getRun('run-1')).thenAnswer((_) async => running);
      return RunsBloc(repository, bus);
    },
    seed: () => const RunsState(runs: <RunInfo>[running], selected: running),
    act: (RunsBloc bloc) => bloc.add(const RunPauseRequested(runId: 'run-1')),
    expect: () => <Matcher>[
      isA<RunsState>().having(
        (s) => s.pendingAction,
        'pending',
        RunAction.pause,
      ),
      isA<RunsState>()
          .having((s) => s.pendingAction, 'pending', isNull)
          .having((s) => s.error, 'error', 'not allowed in this state'),
      isA<RunsState>()
          .having((s) => s.selected?.state, 'state', 'running')
          .having((s) => s.error, 'error', 'not allowed in this state'),
    ],
    verify: (_) {
      verify(() => repository.listRuns()).called(1);
      verify(() => repository.getRun('run-1')).called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'checkpoints load into the selected run',
    build: () {
      when(() => repository.getCheckpoints('run-1'))
          .thenAnswer((_) async => <CheckpointInfo>[restorableCheckpoint]);
      return RunsBloc(repository, bus);
    },
    seed: () => const RunsState(runs: <RunInfo>[running], selected: running),
    act: (RunsBloc bloc) =>
        bloc.add(const CheckpointsLoadRequested(runId: 'run-1')),
    expect: () => <Matcher>[
      isA<RunsState>().having((s) => s.checkpointsLoading, 'loading', isTrue),
      isA<RunsState>()
          .having((s) => s.checkpointsLoading, 'loading', isFalse)
          .having((s) => s.checkpoints, 'checkpoints', hasLength(1)),
    ],
    verify: (_) {
      verify(() => repository.getCheckpoints('run-1')).called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'restore without the confirmation flag never calls the repository',
    build: () => RunsBloc(repository, bus),
    seed: () => RunsState(
      runs: const <RunInfo>[running],
      selected: running,
      checkpoints: <CheckpointInfo>[restorableCheckpoint],
    ),
    act: (RunsBloc bloc) => bloc.add(
      const CheckpointRestoreRequested(runId: 'run-1', checkpointId: 'cp-1'),
    ),
    expect: () => <RunsState>[],
    verify: (_) {
      verifyNever(() => repository.restoreCheckpoint(any(), any()));
    },
  );

  blocTest<RunsBloc, RunsState>(
    'a confirmed restore updates the selected run',
    build: () {
      final RunInfo restored = running.copyWith(state: 'completed');
      when(() => repository.restoreCheckpoint('run-1', 'cp-1'))
          .thenAnswer((_) async => restored);
      return RunsBloc(repository, bus);
    },
    seed: () => RunsState(
      runs: const <RunInfo>[running],
      selected: running,
      checkpoints: <CheckpointInfo>[restorableCheckpoint],
    ),
    act: (RunsBloc bloc) => bloc.add(
      const CheckpointRestoreRequested(
        runId: 'run-1',
        checkpointId: 'cp-1',
        confirmed: true,
      ),
    ),
    expect: () => <Matcher>[
      isA<RunsState>().having(
        (s) => s.pendingAction,
        'pending',
        RunAction.restore,
      ),
      isA<RunsState>()
          .having((s) => s.pendingAction, 'pending', isNull)
          .having((s) => s.selected?.state, 'state', 'completed'),
    ],
    verify: (_) {
      verify(() => repository.restoreCheckpoint('run-1', 'cp-1')).called(1);
    },
  );

  blocTest<RunsBloc, RunsState>(
    'a non-restorable checkpoint never calls restore',
    build: () => RunsBloc(repository, bus),
    seed: () => RunsState(
      runs: const <RunInfo>[running],
      selected: running,
      checkpoints: <CheckpointInfo>[blockedCheckpoint],
    ),
    act: (RunsBloc bloc) => bloc.add(
      const CheckpointRestoreRequested(
        runId: 'run-1',
        checkpointId: 'cp-2',
        confirmed: true,
      ),
    ),
    expect: () => <Matcher>[
      isA<RunsState>().having(
        (s) => s.error,
        'error',
        'this checkpoint cannot be restored',
      ),
    ],
    verify: (_) {
      verifyNever(() => repository.restoreCheckpoint(any(), any()));
    },
  );
}

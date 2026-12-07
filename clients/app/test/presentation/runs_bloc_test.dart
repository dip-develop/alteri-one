// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/runs_repository.dart';
import 'package:alteri_one_app/domain/app_event.dart';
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
      isA<RunsState>()
          .having((s) => s.runs, 'runs', hasLength(1))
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
      isA<RunsState>().having((s) => s.error, 'error', isNotNull),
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
}

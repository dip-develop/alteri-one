// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/runs_repository.dart';
import 'package:alteri_one_app/domain/checkpoint_info.dart';
import 'package:alteri_one_app/domain/run_action_error.dart';
import 'package:alteri_one_app/domain/run_info.dart';
import 'package:alteri_one_app/presentation/runs/run_detail_screen.dart';
import 'package:alteri_one_app/presentation/runs/runs_bloc.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _FakeRunsRepository implements RunsRepository {
  new({
    required this.run,
    this.checkpoints = const <CheckpointInfo>[],
    this.pauseError,
  });

  final RunInfo run;
  final List<CheckpointInfo> checkpoints;
  final Object? pauseError;
  int restoreCalls = 0;

  @override
  Future<List<RunInfo>> listRuns({String? state, int? limit}) async =>
      <RunInfo>[run];

  @override
  Future<String> createRun({
    required String profile,
    required String input,
  }) async => run.id;

  @override
  Future<RunInfo> getRun(String id) async => run;

  @override
  Future<RunInfo> pauseRun(String id) async {
    final Object? error = pauseError;
    if (error != null) throw error;
    return run.copyWith(state: 'paused');
  }

  @override
  Future<RunInfo> resumeRun(String id) async => run.copyWith(state: 'running');

  @override
  Future<RunInfo> cancelRun(String id) async =>
      run.copyWith(state: 'cancelled');

  @override
  Future<List<CheckpointInfo>> getCheckpoints(String runId) async =>
      checkpoints;

  @override
  Future<RunInfo> restoreCheckpoint(String runId, String checkpointId) async {
    restoreCalls++;
    return run.copyWith(state: 'completed');
  }
}

void main() {
  final DateTime at = DateTime.utc(2026, 12, 7);
  const RunInfo running = RunInfo(
    id: 'run-1',
    profile: 'assistant',
    state: 'running',
    steps: 3,
    changedFiles: <String>['lib/a.dart'],
  );

  Future<void> pumpDetail(WidgetTester tester, RunsBloc bloc) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: BlocProvider<RunsBloc>.value(
            value: bloc,
            child: const RunDetailScreen(),
          ),
        ),
      ),
    );
  }

  Future<void> selectRun(WidgetTester tester, RunsBloc bloc) async {
    bloc.add(const RunsLoadRequested());
    await tester.pumpAndSettle();
    bloc.add(const RunsSelected(runId: 'run-1'));
    await tester.pumpAndSettle();
  }

  testWidgets('a non-restorable checkpoint disables restore', (
    WidgetTester tester,
  ) async {
    final _FakeRunsRepository repository = _FakeRunsRepository(
      run: running,
      checkpoints: <CheckpointInfo>[
        CheckpointInfo(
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
        ),
      ],
    );
    final AppEventBus bus = AppEventBus();
    final RunsBloc bloc = RunsBloc(repository, bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await pumpDetail(tester, bloc);
    await selectRun(tester, bloc);

    expect(find.textContaining('not restorable'), findsOneWidget);
    final Finder restore = find.widgetWithText(TextButton, 'Restore');
    expect(restore, findsOneWidget);
    expect(tester.widget<TextButton>(restore).onPressed, isNull);
  });

  testWidgets('a 409 action conflict shows the not-allowed message', (
    WidgetTester tester,
  ) async {
    final _FakeRunsRepository repository = _FakeRunsRepository(
      run: running,
      pauseError: const RunNotAllowedError(),
    );
    final AppEventBus bus = AppEventBus();
    final RunsBloc bloc = RunsBloc(repository, bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await pumpDetail(tester, bloc);
    await selectRun(tester, bloc);

    await tester.tap(find.widgetWithText(FilledButton, 'Pause'));
    await tester.pumpAndSettle();

    expect(find.text('not allowed in this state'), findsOneWidget);
  });

  testWidgets('restore is behind a confirmation dialog', (
    WidgetTester tester,
  ) async {
    final _FakeRunsRepository repository = _FakeRunsRepository(
      run: running,
      checkpoints: <CheckpointInfo>[
        CheckpointInfo(
          id: 'cp-1',
          files: const <CheckpointFileInfo>[
            CheckpointFileInfo(
              path: 'lib/a.dart',
              sha256: 'aa',
              restorable: true,
            ),
          ],
          transcriptSeq: 2,
          at: at,
        ),
      ],
    );
    final AppEventBus bus = AppEventBus();
    final RunsBloc bloc = RunsBloc(repository, bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await pumpDetail(tester, bloc);
    await selectRun(tester, bloc);

    await tester.tap(find.widgetWithText(TextButton, 'Restore'));
    await tester.pumpAndSettle();

    expect(find.text('Restore checkpoint?'), findsOneWidget);
    expect(repository.restoreCalls, 0);

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Restore'),
      ),
    );
    await tester.pumpAndSettle();

    expect(repository.restoreCalls, 1);
  });

  testWidgets('cancelling the restore dialog leaves the repository untouched', (
    WidgetTester tester,
  ) async {
    final _FakeRunsRepository repository = _FakeRunsRepository(
      run: running,
      checkpoints: <CheckpointInfo>[
        CheckpointInfo(
          id: 'cp-1',
          files: const <CheckpointFileInfo>[
            CheckpointFileInfo(
              path: 'lib/a.dart',
              sha256: 'aa',
              restorable: true,
            ),
          ],
          transcriptSeq: 2,
          at: at,
        ),
      ],
    );
    final AppEventBus bus = AppEventBus();
    final RunsBloc bloc = RunsBloc(repository, bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await pumpDetail(tester, bloc);
    await selectRun(tester, bloc);

    await tester.tap(find.widgetWithText(TextButton, 'Restore'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextButton, 'Cancel'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(repository.restoreCalls, 0);
  });
}

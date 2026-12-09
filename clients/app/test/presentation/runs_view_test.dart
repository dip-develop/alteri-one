// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/runs_repository.dart';
import 'package:alteri_one_app/domain/checkpoint_info.dart';
import 'package:alteri_one_app/domain/run_info.dart';
import 'package:alteri_one_app/presentation/runs/runs_bloc.dart';
import 'package:alteri_one_app/presentation/runs/runs_view.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _FakeRunsRepository implements RunsRepository {
  @override
  Future<List<RunInfo>> listRuns({String? state, int? limit}) async =>
      <RunInfo>[];

  @override
  Future<String> createRun({
    required String profile,
    required String input,
  }) async => 'run-1';

  @override
  Future<RunInfo> getRun(String id) async =>
      RunInfo(id: id, profile: 'assistant', state: 'running');

  @override
  Future<RunInfo> pauseRun(String id) => getRun(id);

  @override
  Future<RunInfo> resumeRun(String id) => getRun(id);

  @override
  Future<RunInfo> cancelRun(String id) => getRun(id);

  @override
  Future<List<CheckpointInfo>> getCheckpoints(String runId) async =>
      <CheckpointInfo>[];

  @override
  Future<RunInfo> restoreCheckpoint(String runId, String checkpointId) =>
      getRun(runId);
}

void main() {
  testWidgets('Run is disabled while the input is empty', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final RunsBloc bloc = RunsBloc(_FakeRunsRepository(), bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: BlocProvider<RunsBloc>.value(
            value: bloc,
            child: const RunsView(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('No runs yet.'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Run'))
          .onPressed,
      isNull,
    );

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();

    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Run'))
          .onPressed,
      isNotNull,
    );
  });
}

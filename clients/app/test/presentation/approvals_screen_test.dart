// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/approvals_repository.dart';
import 'package:alteri_one_app/domain/approval_error.dart';
import 'package:alteri_one_app/domain/approval_info.dart';
import 'package:alteri_one_app/domain/read_only_notice.dart';
import 'package:alteri_one_app/presentation/approvals/approvals_bloc.dart';
import 'package:alteri_one_app/presentation/approvals/approvals_screen.dart';
import 'package:alteri_one_app/presentation/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _FakeApprovalsRepository implements ApprovalsRepository {
  new({
    this.approvals = const <ApprovalInfo>[],
    this.listError,
    this.decideError,
    this.pendingDecision,
  });

  final List<ApprovalInfo> approvals;
  Object? listError;
  final Object? decideError;
  final Completer<void>? pendingDecision;
  final Set<String> _decided = <String>{};
  final List<(String, bool)> decisions = <(String, bool)>[];
  int listCalls = 0;

  @override
  Future<List<ApprovalInfo>> listApprovals() {
    listCalls++;
    final Object? error = listError;
    if (error != null) throw error;
    return Future<List<ApprovalInfo>>.value(
      approvals
          .where((ApprovalInfo approval) => !_decided.contains(approval.id))
          .toList(),
    );
  }

  @override
  Future<void> decideApproval(String id, bool approved) {
    decisions.add((id, approved));
    final Object? error = decideError;
    if (error != null) throw error;
    final Completer<void>? pending = pendingDecision;
    if (pending != null) {
      return pending.future.then((_) {
        _decided.add(id);
      });
    }
    _decided.add(id);
    return Future<void>.value();
  }
}

Future<void> _pumpApprovals(WidgetTester tester, ApprovalsBloc bloc) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: BlocProvider<ApprovalsBloc>.value(
          value: bloc,
          child: const ApprovalsScreen(),
        ),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 6; i++) {
    await tester.pump();
  }
}

void main() {
  final ApprovalInfo approval = ApprovalInfo(
    id: 'a1',
    runId: 'run-1',
    tool: 'write_file',
    input: <String, Object?>{
      'path': 'notes/demo.txt',
      'content': 'hello from devd',
    },
    deadline: DateTime.utc(2026, 12, 14, 10, 5),
  );

  ApprovalsBloc blocFor(_FakeApprovalsRepository repository) {
    final AppEventBus bus = AppEventBus();
    final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);
    return bloc;
  }

  testWidgets('a card shows the tool, run, formatted input, and deadline', (
    WidgetTester tester,
  ) async {
    final ApprovalsBloc bloc = blocFor(
      _FakeApprovalsRepository(approvals: <ApprovalInfo>[approval]),
    );

    await _pumpApprovals(tester, bloc);
    await _settle(tester);

    expect(find.text('Approvals'), findsOneWidget);
    expect(find.text('write_file'), findsOneWidget);
    expect(find.textContaining('run-1'), findsOneWidget);
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      '{\n'
      '  "path": "notes/demo.txt",\n'
      '  "content": "hello from devd"\n'
      '}',
    );
    expect(find.text('Deadline: 2026-12-14T10:05:00.000Z'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Approve'))
          .onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Deny'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('a card without input says the input is not available', (
    WidgetTester tester,
  ) async {
    final ApprovalInfo withoutInput = ApprovalInfo(
      id: 'a2',
      runId: 'run-1',
      tool: 'read_file',
      deadline: DateTime.utc(2026, 12, 14, 10, 5),
    );
    final ApprovalsBloc bloc = blocFor(
      _FakeApprovalsRepository(approvals: <ApprovalInfo>[withoutInput]),
    );

    await _pumpApprovals(tester, bloc);
    await _settle(tester);

    expect(find.text('Input: not available'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
  });

  testWidgets('Approve records an approval decision', (
    WidgetTester tester,
  ) async {
    final _FakeApprovalsRepository repository = _FakeApprovalsRepository(
      approvals: <ApprovalInfo>[approval],
    );
    final ApprovalsBloc bloc = blocFor(repository);

    await _pumpApprovals(tester, bloc);
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Approve'));
    await _settle(tester);

    expect(repository.decisions, <(String, bool)>[('a1', true)]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('write_file'), findsNothing);
  });

  testWidgets('Deny records a denial decision', (WidgetTester tester) async {
    final _FakeApprovalsRepository repository = _FakeApprovalsRepository(
      approvals: <ApprovalInfo>[approval],
    );
    final ApprovalsBloc bloc = blocFor(repository);

    await _pumpApprovals(tester, bloc);
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, 'Deny'));
    await _settle(tester);

    expect(repository.decisions, <(String, bool)>[('a1', false)]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('write_file'), findsNothing);
  });

  testWidgets(
    'a read-only decision disables the buttons behind the notice, not a dialog',
    (WidgetTester tester) async {
      final ApprovalsBloc bloc = blocFor(
        _FakeApprovalsRepository(
          approvals: <ApprovalInfo>[approval],
          decideError: const ApprovalReadOnlyError(
            approvalApproveReadOnlyNotice,
          ),
        ),
      );

      await _pumpApprovals(tester, bloc);
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Approve'));
      await _settle(tester);

      expect(find.text(approvalApproveReadOnlyNotice), findsOneWidget);
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Approve'))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Deny'))
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets('buttons stay disabled while a decision is pending', (
    WidgetTester tester,
  ) async {
    final Completer<void> pending = Completer<void>();
    final _FakeApprovalsRepository repository = _FakeApprovalsRepository(
      approvals: <ApprovalInfo>[approval],
      pendingDecision: pending,
    );
    final ApprovalsBloc bloc = blocFor(repository);
    // A pending decision keeps a handler alive; complete it before the bloc
    // closes so a failed assertion cannot hang the teardown.
    addTearDown(() {
      if (!pending.isCompleted) pending.complete();
    });

    await _pumpApprovals(tester, bloc);
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Approve'));
    await _settle(tester);

    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Approve'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Deny'))
          .onPressed,
      isNull,
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Deny'));
    await _settle(tester);
    expect(repository.decisions, <(String, bool)>[('a1', true)]);

    pending.complete();
    await _settle(tester);
    expect(find.text('write_file'), findsNothing);
  });

  testWidgets('an empty list shows the empty message', (
    WidgetTester tester,
  ) async {
    final ApprovalsBloc bloc = blocFor(_FakeApprovalsRepository());

    await _pumpApprovals(tester, bloc);
    await _settle(tester);

    expect(find.text('No pending approvals.'), findsOneWidget);
  });

  testWidgets('a failed list shows the error and Retry reloads', (
    WidgetTester tester,
  ) async {
    final _FakeApprovalsRepository repository = _FakeApprovalsRepository(
      approvals: <ApprovalInfo>[approval],
      listError: const ApprovalFailure('list failed'),
    );
    final ApprovalsBloc bloc = blocFor(repository);

    await _pumpApprovals(tester, bloc);
    await _settle(tester);

    expect(find.text('list failed'), findsOneWidget);
    expect(repository.listCalls, 1);

    repository.listError = null;
    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await _settle(tester);

    expect(repository.listCalls, 2);
    expect(find.text('list failed'), findsNothing);
    expect(find.text('write_file'), findsOneWidget);
  });
}

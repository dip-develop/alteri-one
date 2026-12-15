// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/approvals_repository.dart';
import 'package:alteri_one_app/domain/app_event.dart';
import 'package:alteri_one_app/domain/approval_error.dart';
import 'package:alteri_one_app/domain/approval_info.dart';
import 'package:alteri_one_app/domain/read_only_notice.dart';
import 'package:alteri_one_app/presentation/approvals/approvals_bloc.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockApprovalsRepository extends Mock
    implements ApprovalsRepository {}

void main() {
  final DateTime at = DateTime.utc(2026, 12, 7);
  final ApprovalInfo approval1 = ApprovalInfo(
    id: 'a1',
    runId: 'run-1',
    tool: 'shell',
    input: <String, Object?>{'command': 'ls -la'},
    deadline: DateTime.utc(2026, 12, 14, 10, 5),
  );
  final ApprovalInfo approval2 = ApprovalInfo(
    id: 'a2',
    runId: 'run-1',
    tool: 'read_file',
    deadline: DateTime.utc(2026, 12, 14, 10, 5),
  );

  late _MockApprovalsRepository repository;
  late AppEventBus bus;

  setUp(() {
    repository = _MockApprovalsRepository();
    bus = AppEventBus();
  });

  tearDown(() => bus.close());

  ApprovalsState loadedWith(List<ApprovalInfo> approvals) =>
      ApprovalsState(approvals: approvals, loaded: true);

  blocTest<ApprovalsBloc, ApprovalsState>(
    'load success shows the pending approvals',
    build: () {
      when(() => repository.listApprovals())
          .thenAnswer((_) async => <ApprovalInfo>[approval1]);
      return ApprovalsBloc(repository, bus);
    },
    act: (ApprovalsBloc bloc) => bloc.add(const ApprovalsLoadRequested()),
    expect: () => <Matcher>[
      isA<ApprovalsState>().having((s) => s.loading, 'loading', isTrue),
      isA<ApprovalsState>()
          .having((s) => s.loading, 'loading', isFalse)
          .having((s) => s.loaded, 'loaded', isTrue)
          .having((s) => s.approvals, 'approvals', hasLength(1))
          .having((s) => s.approvals.single.id, 'approval id', 'a1')
          .having((s) => s.error, 'error', isNull)
          .having((s) => s.readOnly, 'readOnly', isFalse),
    ],
    verify: (_) {
      verify(() => repository.listApprovals()).called(1);
    },
  );

  blocTest<ApprovalsBloc, ApprovalsState>(
    'a read-only list sets the read-only flag with the generic notice',
    build: () {
      when(() => repository.listApprovals())
          .thenThrow(const ApprovalReadOnlyError());
      return ApprovalsBloc(repository, bus);
    },
    act: (ApprovalsBloc bloc) => bloc.add(const ApprovalsLoadRequested()),
    expect: () => <Matcher>[
      isA<ApprovalsState>().having((s) => s.loading, 'loading', isTrue),
      isA<ApprovalsState>()
          .having((s) => s.loading, 'loading', isFalse)
          .having((s) => s.loaded, 'loaded', isTrue)
          .having((s) => s.readOnly, 'readOnly', isTrue)
          .having((s) => s.readOnlyMessage, 'message', readOnlyNotice)
          .having((s) => s.error, 'error', isNull),
    ],
  );

  blocTest<ApprovalsBloc, ApprovalsState>(
    'a load failure reports the translated message',
    build: () {
      when(() => repository.listApprovals()).thenThrow(
        const ApprovalFailure('the daemon could not complete the request'),
      );
      return ApprovalsBloc(repository, bus);
    },
    act: (ApprovalsBloc bloc) => bloc.add(const ApprovalsLoadRequested()),
    expect: () => <Matcher>[
      isA<ApprovalsState>().having((s) => s.loading, 'loading', isTrue),
      isA<ApprovalsState>()
          .having((s) => s.loading, 'loading', isFalse)
          .having((s) => s.loaded, 'loaded', isTrue)
          .having(
            (s) => s.error,
            'error',
            'the daemon could not complete the request',
          )
          .having((s) => s.readOnly, 'readOnly', isFalse),
    ],
  );

  test('a successful decision refetches and the card disappears', () async {
    var loads = 0;
    when(() => repository.listApprovals()).thenAnswer((_) async {
      loads++;
      return loads == 1 ? <ApprovalInfo>[approval1] : const <ApprovalInfo>[];
    });
    when(() => repository.decideApproval('a1', true)).thenAnswer((_) async {});
    final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
    addTearDown(bloc.close);

    bloc.add(const ApprovalsLoadRequested());
    await pumpEventQueue();
    expect(bloc.state.approvals.single.id, 'a1');

    bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true));
    await pumpEventQueue();
    await pumpEventQueue();

    expect(bloc.state.approvals, isEmpty);
    expect(bloc.state.pendingId, isNull);
    expect(bloc.state.error, isNull);
    verify(() => repository.decideApproval('a1', true)).called(1);
    verify(() => repository.listApprovals()).called(2);
  });

  test('a read-only decision sets read-only and does not refetch', () async {
    when(() => repository.listApprovals())
        .thenAnswer((_) async => <ApprovalInfo>[approval1]);
    when(() => repository.decideApproval('a1', true))
        .thenThrow(const ApprovalReadOnlyError(approvalApproveReadOnlyNotice));
    final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
    addTearDown(bloc.close);

    bloc.add(const ApprovalsLoadRequested());
    await pumpEventQueue();
    bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true));
    await pumpEventQueue();
    await pumpEventQueue();

    expect(bloc.state.readOnly, isTrue);
    expect(bloc.state.readOnlyMessage, approvalApproveReadOnlyNotice);
    expect(bloc.state.error, isNull);
    expect(bloc.state.pendingId, isNull);
    expect(bloc.state.approvals.single.id, 'a1');
    verify(() => repository.listApprovals()).called(1);
    verify(() => repository.decideApproval('a1', true)).called(1);
  });

  blocTest<ApprovalsBloc, ApprovalsState>(
    'an already-decided decision reports the message and refetches',
    build: () {
      when(() => repository.decideApproval('a1', true))
          .thenThrow(const ApprovalAlreadyDecidedError());
      when(() => repository.listApprovals())
          .thenAnswer((_) async => const <ApprovalInfo>[]);
      return ApprovalsBloc(repository, bus);
    },
    seed: () => loadedWith(<ApprovalInfo>[approval1]),
    act: (ApprovalsBloc bloc) =>
        bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true)),
    expect: () => <Matcher>[
      isA<ApprovalsState>()
          .having((s) => s.pendingId, 'pending', 'a1')
          .having((s) => s.error, 'error', isNull),
      isA<ApprovalsState>()
          .having((s) => s.pendingId, 'pending', isNull)
          .having((s) => s.error, 'error', 'the approval was already decided'),
      isA<ApprovalsState>()
          .having((s) => s.approvals, 'approvals', isEmpty)
          .having((s) => s.error, 'error', 'the approval was already decided'),
    ],
    verify: (_) {
      verify(() => repository.decideApproval('a1', true)).called(1);
      verify(() => repository.listApprovals()).called(1);
    },
  );

  blocTest<ApprovalsBloc, ApprovalsState>(
    'a not-found decision reports the message and refetches',
    build: () {
      when(() => repository.decideApproval('a1', true))
          .thenThrow(const ApprovalNotFoundError());
      when(() => repository.listApprovals())
          .thenAnswer((_) async => const <ApprovalInfo>[]);
      return ApprovalsBloc(repository, bus);
    },
    seed: () => loadedWith(<ApprovalInfo>[approval1]),
    act: (ApprovalsBloc bloc) =>
        bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true)),
    expect: () => <Matcher>[
      isA<ApprovalsState>()
          .having((s) => s.pendingId, 'pending', 'a1')
          .having((s) => s.error, 'error', isNull),
      isA<ApprovalsState>()
          .having((s) => s.pendingId, 'pending', isNull)
          .having((s) => s.error, 'error', 'the approval was not found'),
      isA<ApprovalsState>()
          .having((s) => s.approvals, 'approvals', isEmpty)
          .having((s) => s.error, 'error', 'the approval was not found'),
    ],
    verify: (_) {
      verify(() => repository.decideApproval('a1', true)).called(1);
      verify(() => repository.listApprovals()).called(1);
    },
  );

  blocTest<ApprovalsBloc, ApprovalsState>(
    'a generic decision failure keeps the card and shows the error',
    build: () {
      when(() => repository.decideApproval('a1', true)).thenThrow(
        const ApprovalFailure('the daemon could not complete the request'),
      );
      return ApprovalsBloc(repository, bus);
    },
    seed: () => loadedWith(<ApprovalInfo>[approval1]),
    act: (ApprovalsBloc bloc) =>
        bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true)),
    expect: () => <Matcher>[
      isA<ApprovalsState>().having((s) => s.pendingId, 'pending', 'a1'),
      isA<ApprovalsState>()
          .having((s) => s.pendingId, 'pending', isNull)
          .having(
            (s) => s.error,
            'error',
            'the daemon could not complete the request',
          )
          .having((s) => s.approvals.single.id, 'approval id', 'a1')
          .having((s) => s.readOnly, 'readOnly', isFalse),
    ],
    verify: (_) {
      verify(() => repository.decideApproval('a1', true)).called(1);
      verifyNever(() => repository.listApprovals());
    },
  );

  test('a duplicate decision while one is pending is ignored', () async {
    final Completer<void> decided = Completer<void>();
    when(() => repository.listApprovals())
        .thenAnswer((_) async => <ApprovalInfo>[approval1]);
    when(() => repository.decideApproval('a1', true))
        .thenAnswer((_) => decided.future);
    when(() => repository.decideApproval(any(), any()))
        .thenAnswer((_) => decided.future);
    final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
    addTearDown(bloc.close);
    // A pending decision keeps a handler alive; complete it before the bloc
    // closes so a failed assertion cannot hang the teardown.
    addTearDown(() {
      if (!decided.isCompleted) decided.complete();
    });

    bloc.add(const ApprovalsLoadRequested());
    await pumpEventQueue();

    bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true));
    await pumpEventQueue();
    expect(bloc.state.pendingId, 'a1');

    bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true));
    bloc.add(const ApprovalDecisionRequested(id: 'a2', approved: false));
    await pumpEventQueue();
    verify(() => repository.decideApproval('a1', true)).called(1);
    verifyNever(() => repository.decideApproval('a2', false));

    decided.complete();
    await pumpEventQueue();
    await pumpEventQueue();
    expect(bloc.state.pendingId, isNull);
  });

  blocTest<ApprovalsBloc, ApprovalsState>(
    'an approval requested event reloads the list',
    build: () {
      when(() => repository.listApprovals())
          .thenAnswer((_) async => <ApprovalInfo>[approval1, approval2]);
      return ApprovalsBloc(repository, bus);
    },
    seed: () => loadedWith(<ApprovalInfo>[approval1]),
    act: (ApprovalsBloc bloc) async {
      bus.add(
        ApprovalRequestedEvent(
          at: at,
          approvalId: 'a2',
          runId: 'run-1',
          tool: 'read_file',
        ),
      );
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<ApprovalsState>().having((s) => s.loading, 'loading', isTrue),
      isA<ApprovalsState>()
          .having((s) => s.loading, 'loading', isFalse)
          .having((s) => s.approvals, 'approvals', hasLength(2)),
    ],
    verify: (_) {
      verify(() => repository.listApprovals()).called(1);
    },
  );

  blocTest<ApprovalsBloc, ApprovalsState>(
    'an approval resolved event removes the approval locally and reloads',
    build: () {
      when(() => repository.listApprovals())
          .thenAnswer((_) async => <ApprovalInfo>[approval2]);
      return ApprovalsBloc(repository, bus);
    },
    seed: () => loadedWith(<ApprovalInfo>[approval1, approval2]),
    act: (ApprovalsBloc bloc) async {
      bus.add(ApprovalResolvedEvent(at: at, approvalId: 'a1', granted: true));
      await pumpEventQueue();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<ApprovalsState>()
          .having(
            (s) => s.approvals.map((ApprovalInfo a) => a.id),
            'ids',
            <String>['a2'],
          )
          .having((s) => s.loading, 'loading', isFalse),
      isA<ApprovalsState>().having((s) => s.loading, 'loading', isTrue),
      isA<ApprovalsState>().having((s) => s.loading, 'loading', isFalse).having(
        (s) => s.approvals.map((ApprovalInfo a) => a.id),
        'ids',
        <String>['a2'],
      ),
    ],
    verify: (_) {
      verify(() => repository.listApprovals()).called(1);
    },
  );

  blocTest<ApprovalsBloc, ApprovalsState>(
    'an unrelated run event is a no-op',
    build: () => ApprovalsBloc(repository, bus),
    seed: () => loadedWith(<ApprovalInfo>[approval1]),
    act: (ApprovalsBloc bloc) async {
      bus.add(RunStartedEvent(at: at, runId: 'run-1', profile: 'assistant'));
      await pumpEventQueue();
    },
    expect: () => <ApprovalsState>[],
    verify: (_) {
      verifyNever(() => repository.listApprovals());
    },
  );

  test(
    'a successful load clears read-only from a read-only decision',
    () async {
      when(() => repository.listApprovals())
          .thenAnswer((_) async => <ApprovalInfo>[approval1]);
      when(
        () => repository.decideApproval('a1', true),
      ).thenThrow(const ApprovalReadOnlyError(approvalApproveReadOnlyNotice));
      final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
      addTearDown(bloc.close);

      bloc.add(const ApprovalsLoadRequested());
      await pumpEventQueue();
      bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true));
      await pumpEventQueue();
      await pumpEventQueue();
      expect(bloc.state.readOnly, isTrue);
      expect(bloc.state.readOnlyMessage, approvalApproveReadOnlyNotice);

      bloc.add(const ApprovalsLoadRequested());
      await pumpEventQueue();
      await pumpEventQueue();

      // readOnly false is what re-enables the decision buttons in the pane.
      expect(bloc.state.readOnly, isFalse);
      expect(bloc.state.readOnlyMessage, isNull);
      expect(bloc.state.error, isNull);
      expect(bloc.state.approvals.single.id, 'a1');
    },
  );

  test('a failed refetch after a conflict keeps the message and cards and '
      'clears the loading left by a superseded load', () async {
    final Completer<List<ApprovalInfo>> pendingLoad =
        Completer<List<ApprovalInfo>>();
    var loads = 0;
    when(() => repository.listApprovals()).thenAnswer((_) {
      loads++;
      if (loads == 1) {
        return Future<List<ApprovalInfo>>.value(<ApprovalInfo>[approval1]);
      }
      if (loads == 2) return pendingLoad.future;
      return Future<List<ApprovalInfo>>.error(
        const ApprovalFailure('the daemon could not complete the request'),
      );
    });
    when(() => repository.decideApproval('a1', true))
        .thenThrow(const ApprovalAlreadyDecidedError());
    final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
    addTearDown(bloc.close);
    addTearDown(() {
      if (!pendingLoad.isCompleted) {
        pendingLoad.complete(<ApprovalInfo>[approval2]);
      }
    });

    bloc.add(const ApprovalsLoadRequested());
    await pumpEventQueue();
    expect(bloc.state.approvals.single.id, 'a1');

    bloc.add(const ApprovalsLoadRequested());
    await pumpEventQueue();
    expect(bloc.state.loading, isTrue);

    bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true));
    await pumpEventQueue();
    await pumpEventQueue();

    expect(bloc.state.error, 'the approval was already decided');
    expect(bloc.state.approvals.single.id, 'a1');
    expect(bloc.state.loading, isFalse);
    expect(bloc.state.pendingId, isNull);

    pendingLoad.complete(<ApprovalInfo>[approval2]);
    await pumpEventQueue();
    await pumpEventQueue();
    expect(bloc.state.approvals.single.id, 'a1');
    expect(bloc.state.loading, isFalse);
  });

  test(
    'a stale load finishing last does not overwrite the newer load',
    () async {
      final Completer<List<ApprovalInfo>> firstLoad =
          Completer<List<ApprovalInfo>>();
      final Completer<List<ApprovalInfo>> secondLoad =
          Completer<List<ApprovalInfo>>();
      var loads = 0;
      when(() => repository.listApprovals()).thenAnswer((_) {
        loads++;
        return loads == 1 ? firstLoad.future : secondLoad.future;
      });
      final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
      addTearDown(bloc.close);
      addTearDown(() {
        if (!firstLoad.isCompleted) {
          firstLoad.complete(<ApprovalInfo>[approval1]);
        }
        if (!secondLoad.isCompleted) {
          secondLoad.complete(<ApprovalInfo>[approval2]);
        }
      });

      bloc.add(const ApprovalsLoadRequested());
      await pumpEventQueue();
      bloc.add(const ApprovalsLoadRequested());
      await pumpEventQueue();

      secondLoad.complete(<ApprovalInfo>[approval2]);
      await pumpEventQueue();
      await pumpEventQueue();
      expect(bloc.state.approvals.single.id, 'a2');
      expect(bloc.state.loading, isFalse);

      firstLoad.complete(<ApprovalInfo>[approval1]);
      await pumpEventQueue();
      await pumpEventQueue();
      expect(bloc.state.approvals.single.id, 'a2');
      expect(bloc.state.loading, isFalse);
    },
  );

  test(
    'a conflict refetch superseding an in-flight load clears loading',
    () async {
      final Completer<List<ApprovalInfo>> pendingLoad =
          Completer<List<ApprovalInfo>>();
      var loads = 0;
      when(() => repository.listApprovals()).thenAnswer((_) {
        loads++;
        if (loads == 1) {
          return Future<List<ApprovalInfo>>.value(<ApprovalInfo>[approval1]);
        }
        if (loads == 2) return pendingLoad.future;
        return Future<List<ApprovalInfo>>.value(<ApprovalInfo>[approval2]);
      });
      when(() => repository.decideApproval('a1', true))
          .thenThrow(const ApprovalAlreadyDecidedError());
      final ApprovalsBloc bloc = ApprovalsBloc(repository, bus);
      addTearDown(bloc.close);
      addTearDown(() {
        if (!pendingLoad.isCompleted) {
          pendingLoad.complete(<ApprovalInfo>[approval1]);
        }
      });

      bloc.add(const ApprovalsLoadRequested());
      await pumpEventQueue();
      expect(bloc.state.approvals.single.id, 'a1');

      bloc.add(const ApprovalsLoadRequested());
      await pumpEventQueue();
      expect(bloc.state.loading, isTrue);

      bloc.add(const ApprovalDecisionRequested(id: 'a1', approved: true));
      await pumpEventQueue();
      await pumpEventQueue();

      expect(bloc.state.approvals.single.id, 'a2');
      expect(bloc.state.error, 'the approval was already decided');
      expect(bloc.state.loading, isFalse);
      expect(bloc.state.pendingId, isNull);

      pendingLoad.complete(<ApprovalInfo>[approval1]);
      await pumpEventQueue();
      await pumpEventQueue();
      expect(bloc.state.approvals.single.id, 'a2');
      expect(bloc.state.loading, isFalse);
    },
  );
}

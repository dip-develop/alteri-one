// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_app/app.dart';
import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/approvals_repository.dart';
import 'package:alteri_one_app/data/chat_repository.dart';
import 'package:alteri_one_app/data/connection_repository.dart';
import 'package:alteri_one_app/data/doctor_repository.dart';
import 'package:alteri_one_app/data/extensions_repository.dart';
import 'package:alteri_one_app/data/runs_repository.dart';
import 'package:alteri_one_app/data/triggers_repository.dart';
import 'package:alteri_one_app/di/injection.dart';
import 'package:alteri_one_app/domain/app_config.dart';
import 'package:alteri_one_app/domain/approval_info.dart';
import 'package:alteri_one_app/domain/connection_status.dart';
import 'package:alteri_one_app/domain/run_info.dart';
import 'package:alteri_one_app/presentation/approvals/approvals_bloc.dart';
import 'package:alteri_one_app/presentation/chat/chat_bloc.dart';
import 'package:alteri_one_app/presentation/connection/connection_cubit.dart';
import 'package:alteri_one_app/presentation/diagnostics/diagnostics_cubit.dart';
import 'package:alteri_one_app/presentation/extensions/extensions_cubit.dart';
import 'package:alteri_one_app/presentation/runs/runs_bloc.dart';
import 'package:alteri_one_app/presentation/triggers/triggers_cubit.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockChatRepository extends Mock implements ChatRepository {}

final class _MockRunsRepository extends Mock implements RunsRepository {}

final class _MockApprovalsRepository extends Mock
    implements ApprovalsRepository {}

final class _MockExtensionsRepository extends Mock
    implements ExtensionsRepository {}

final class _MockTriggersRepository extends Mock
    implements TriggersRepository {}

final class _MockDoctorRepository extends Mock implements DoctorRepository {}

final class _CountingConnectionRepository implements ConnectionRepository {
  new(this._base);

  final Uri _base;

  int getInfoCalls = 0;
  int healthCalls = 0;
  final List<int?> sinceValues = <int?>[];
  final List<_FakeSubscription> cancelled = <_FakeSubscription>[];

  @override
  Uri get baseUrl => _base;

  @override
  Future<ServerInfo> getInfo() async {
    getInfoCalls++;
    return ServerInfo(
      protocolVersion: 1,
      sdk: '3.14.0',
      capabilities: const <String>['sse'],
    );
  }

  @override
  void verifyVersion(ServerInfo info) {}

  @override
  Future<String> health() async {
    healthCalls++;
    return 'ok';
  }

  @override
  Stream<AgentEvent> events({int? since}) {
    sinceValues.add(since);
    return _FakeEventStream(this);
  }
}

// A StreamController cancel future does not complete in the testWidgets
// fake-async zone (see connection_screen_test.dart), which would leave
// ConnectionCubit.suspend() awaiting forever; this stream's cancel
// therefore completes immediately. The cubit only listens, never needs
// events from the fake.
final class _FakeEventStream extends Stream<AgentEvent> {
  new(this._repository);

  final _CountingConnectionRepository _repository;

  @override
  StreamSubscription<AgentEvent> listen(
    void Function(AgentEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _FakeSubscription(_repository);
}

final class _FakeSubscription implements StreamSubscription<AgentEvent> {
  new(this._repository);

  final _CountingConnectionRepository _repository;

  bool _cancelled = false;
  bool _paused = false;

  @override
  Future<void> cancel() {
    if (!_cancelled) {
      _cancelled = true;
      _repository.cancelled.add(this);
    }
    return Future<void>.value();
  }

  @override
  void onData(void Function(AgentEvent event)? handler) {}

  @override
  void onError(Function? handler) {}

  @override
  void onDone(void Function()? handler) {}

  @override
  void pause([Future<void>? resumeSignal]) {
    _paused = true;
  }

  @override
  void resume() {
    _paused = false;
  }

  @override
  bool get isPaused => _paused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => Future<E>.value(futureValue);
}

final class _Harness {
  const new({
    required this.repository,
    required this.cubit,
    required this.bus,
    required this.chatBloc,
    required this.runsBloc,
    required this.approvalsBloc,
    required this.extensionsCubit,
    required this.triggersCubit,
    required this.diagnosticsCubit,
  });

  final _CountingConnectionRepository repository;
  final ConnectionCubit cubit;
  final AppEventBus bus;
  final ChatBloc chatBloc;
  final RunsBloc runsBloc;
  final ApprovalsBloc approvalsBloc;
  final ExtensionsCubit extensionsCubit;
  final TriggersCubit triggersCubit;
  final DiagnosticsCubit diagnosticsCubit;

  Future<void> close() async {
    await cubit.close();
    await chatBloc.close();
    await runsBloc.close();
    await approvalsBloc.close();
    await extensionsCubit.close();
    await triggersCubit.close();
    await diagnosticsCubit.close();
    await bus.close();
  }
}

_Harness _registerHarness({required bool isMobile}) {
  final _MockRunsRepository runsRepository = _MockRunsRepository();
  final _MockApprovalsRepository approvalsRepository =
      _MockApprovalsRepository();
  when(runsRepository.listRuns).thenAnswer((_) async => const <RunInfo>[]);
  when(approvalsRepository.listApprovals)
      .thenAnswer((_) async => const <ApprovalInfo>[]);

  final _CountingConnectionRepository repository =
      _CountingConnectionRepository(Uri.parse('http://127.0.0.1:4242'));
  final AppEventBus bus = AppEventBus();
  final ConnectionCubit cubit = ConnectionCubit(repository, bus);
  final ChatBloc chatBloc = ChatBloc(_MockChatRepository(), bus);
  final RunsBloc runsBloc = RunsBloc(runsRepository, bus);
  final ApprovalsBloc approvalsBloc = ApprovalsBloc(approvalsRepository, bus);
  final ExtensionsCubit extensionsCubit = ExtensionsCubit(
    _MockExtensionsRepository(),
  );
  final TriggersCubit triggersCubit = TriggersCubit(_MockTriggersRepository());
  final DiagnosticsCubit diagnosticsCubit = DiagnosticsCubit(
    _MockDoctorRepository(),
  );

  getIt.registerSingleton<AppConfig>(
    AppConfig(baseUrl: Uri.parse('http://127.0.0.1:4242'), isMobile: isMobile),
  );
  getIt.registerSingleton<ConnectionCubit>(cubit);
  getIt.registerSingleton<RunsBloc>(runsBloc);
  getIt.registerSingleton<ChatBloc>(chatBloc);
  getIt.registerSingleton<ExtensionsCubit>(extensionsCubit);
  getIt.registerSingleton<TriggersCubit>(triggersCubit);
  getIt.registerSingleton<DiagnosticsCubit>(diagnosticsCubit);
  getIt.registerSingleton<ApprovalsBloc>(approvalsBloc);

  return _Harness(
    repository: repository,
    cubit: cubit,
    bus: bus,
    chatBloc: chatBloc,
    runsBloc: runsBloc,
    approvalsBloc: approvalsBloc,
    extensionsCubit: extensionsCubit,
    triggersCubit: triggersCubit,
    diagnosticsCubit: diagnosticsCubit,
  );
}

// Flutter's lifecycle listeners assert the platform transition order
// (resumed -> inactive -> hidden -> paused -> hidden -> inactive ->
// resumed), so each simulation walks that sequence to its target.
Future<void> _simulate(WidgetTester tester, AppLifecycleState state) async {
  final List<AppLifecycleState> sequence = switch (state) {
    AppLifecycleState.paused => <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ],
    AppLifecycleState.resumed => <AppLifecycleState>[
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ],
    _ => <AppLifecycleState>[state],
  };
  for (final AppLifecycleState step in sequence) {
    WidgetsBinding.instance.handleAppLifecycleStateChanged(step);
  }
  await tester.pump();
  await tester.pump();
}

void main() {
  group('mobile', () {
    testWidgets('pauses suspend the connection and resumes re-probe', (
      WidgetTester tester,
    ) async {
      final _Harness harness = _registerHarness(isMobile: true);
      addTearDown(() async {
        await harness.close();
        await getIt.reset();
      });

      await tester.pumpWidget(const AlteriOneApp());
      await tester.pump();
      await tester.pump();

      expect(harness.cubit.state.status, ConnectionStatus.connected);
      expect(harness.repository.getInfoCalls, 1);
      expect(find.textContaining('Connected'), findsOneWidget);

      await _simulate(tester, AppLifecycleState.paused);

      // The suspended state is asserted on the cubit rather than the
      // rendered label: a broadcast emit made under fake-async does not
      // reach the already-mounted BlocBuilder in tests (the label itself
      // is covered by connection_screen_test.dart).
      expect(harness.repository.cancelled, hasLength(1));
      expect(harness.cubit.state.status, ConnectionStatus.suspended);

      await _simulate(tester, AppLifecycleState.resumed);

      expect(harness.repository.getInfoCalls, 2);
      expect(harness.cubit.state.status, ConnectionStatus.connected);
    });
  });

  group('desktop', () {
    testWidgets('lifecycle changes leave the connection alone', (
      WidgetTester tester,
    ) async {
      final _Harness harness = _registerHarness(isMobile: false);
      addTearDown(() async {
        await harness.close();
        await getIt.reset();
      });

      await tester.pumpWidget(const AlteriOneApp());
      await tester.pump();
      await tester.pump();

      expect(harness.cubit.state.status, ConnectionStatus.connected);
      expect(harness.repository.getInfoCalls, 1);

      await _simulate(tester, AppLifecycleState.paused);

      expect(harness.repository.cancelled, isEmpty);
      expect(harness.cubit.state.status, ConnectionStatus.connected);
      expect(find.textContaining('Suspended'), findsNothing);

      await _simulate(tester, AppLifecycleState.resumed);

      expect(harness.repository.getInfoCalls, 1);
      expect(harness.cubit.state.status, ConnectionStatus.connected);
    });
  });
}

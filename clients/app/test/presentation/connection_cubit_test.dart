// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/connection_repository.dart';
import 'package:alteri_one_app/domain/connection_error.dart';
import 'package:alteri_one_app/domain/connection_status.dart';
import 'package:alteri_one_app/presentation/connection/connection_cubit.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockConnectionRepository extends Mock
    implements ConnectionRepository {}

TypeMatcher<ConnectionSnapshot> _hasStatus(ConnectionStatus status) =>
    isA<ConnectionSnapshot>().having(
      (ConnectionSnapshot s) => s.status,
      'status',
      status,
    );

void main() {
  setUpAll(() {
    registerFallbackValue(
      ServerInfo(
        protocolVersion: 1,
        sdk: '0.0.0',
        capabilities: const <String>[],
      ),
    );
  });

  final Uri base = Uri.parse('http://127.0.0.1:4242');
  final DateTime at = DateTime.utc(2026, 12, 7);
  final ServerInfo info = ServerInfo(
    protocolVersion: 1,
    sdk: '3.14.0',
    capabilities: const <String>['sse'],
  );

  late _MockConnectionRepository repository;
  late AppEventBus bus;

  setUp(() {
    repository = _MockConnectionRepository();
    bus = AppEventBus();
    when(() => repository.baseUrl).thenReturn(base);
    when(() => repository.getInfo()).thenAnswer((_) async => info);
    when(() => repository.health()).thenAnswer((_) async => 'ok');
    when(() => repository.verifyVersion(any())).thenAnswer((_) {});
  });

  tearDown(() => bus.close());

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'connect probes info, version, and health then subscribes from seq 0',
    build: () {
      final StreamController<AgentEvent> events =
          StreamController<AgentEvent>();
      addTearDown(events.close);
      when(() => repository.events(since: any(named: 'since')))
          .thenAnswer((_) => events.stream);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) => cubit.connect(),
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected)
          .having((s) => s.health, 'health', 'ok')
          .having((s) => s.info, 'info', info),
    ],
    verify: (_) {
      verifyInOrder(<void Function()>[
        () => repository.getInfo(),
        () => repository.verifyVersion(info),
        () => repository.health(),
        () => repository.events(since: 0),
      ]);
    },
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'a probe failure becomes unavailable',
    build: () {
      when(() => repository.getInfo())
          .thenThrow(const ConnectionFailure('daemon down'));
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) => cubit.connect(),
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.unavailable)
          .having((s) => s.message, 'message', contains('daemon down')),
    ],
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'Retry after unavailable connects',
    build: () {
      var calls = 0;
      when(() => repository.getInfo()).thenAnswer((_) async {
        calls++;
        if (calls == 1) throw const ConnectionFailure('daemon down');
        return info;
      });
      final StreamController<AgentEvent> events =
          StreamController<AgentEvent>();
      addTearDown(events.close);
      when(() => repository.events(since: any(named: 'since')))
          .thenAnswer((_) => events.stream);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      await cubit.connect();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.unavailable),
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
    ],
    verify: (_) {
      verify(() => repository.events(since: 0)).called(1);
    },
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'a 401 becomes unauthorized with a token hint',
    build: () {
      when(() => repository.getInfo()).thenThrow(const UnauthorizedError());
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) => cubit.connect(),
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.unauthorized)
          .having((s) => s.message, 'message', contains('ALTERIONE_TOKEN')),
    ],
    verify: (_) {
      verifyNever(() => repository.events(since: any(named: 'since')));
    },
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'a different protocol major version becomes versionMismatch',
    build: () {
      when(() => repository.verifyVersion(any()))
          .thenThrow(const VersionMismatchError(2, 1));
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) => cubit.connect(),
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.versionMismatch)
          .having((s) => s.message, 'message', contains('2')),
    ],
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'server.shutdown becomes shuttingDown and stops the subscription',
    build: () {
      when(() => repository.events(since: any(named: 'since')))
          .thenAnswer((_) => _shutdownController.stream);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      _shutdownController.add(ServerShutdown(at: at));
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.shuttingDown),
    ],
    tearDown: _shutdownController.close,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'a dropped stream reconnects from the last seen seq',
    build: () {
      when(() => repository.events(since: any(named: 'since')))
          .thenAnswer((Invocation invocation) {
            _sinceValues.add(invocation.namedArguments[#since] as int?);
            final StreamController<AgentEvent> controller =
                StreamController<AgentEvent>();
            _dropControllers.add(controller);
            return controller.stream;
          });
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      _dropControllers.first.add(
        RunStarted(at: at, seq: 7, runId: 'run-1', profile: 'assistant'),
      );
      await pumpEventQueue();
      await _dropControllers.first.close();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.connected)
          .having((s) => s.events, 'events', hasLength(1)),
      _hasStatus(ConnectionStatus.reconnecting),
    ],
    verify: (_) {
      expect(_sinceValues, <int?>[0, 7]);
    },
    tearDown: () async {
      for (final StreamController<AgentEvent> controller in _dropControllers) {
        await controller.close();
      }
    },
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'suspend cancels the subscription and preserves events and info',
    build: () {
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      _suspendControllers.first.add(
        RunStarted(at: at, seq: 7, runId: 'run-1', profile: 'assistant'),
      );
      await pumpEventQueue();
      await cubit.suspend();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.connected)
          .having((s) => s.events, 'events', hasLength(1)),
      _hasStatus(ConnectionStatus.suspended)
          .having((s) => s.info, 'info', info)
          .having((s) => s.health, 'health', 'ok')
          .having((s) => s.events, 'events', hasLength(1)),
    ],
    verify: (_) {
      expect(_suspendCancelled, hasLength(1));
    },
    tearDown: _closeSuspendControllers,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'suspend is idempotent',
    build: () {
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      await cubit.suspend();
      await cubit.suspend();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.suspended),
    ],
    verify: (_) {
      expect(_suspendCancelled, hasLength(1));
    },
    tearDown: _closeSuspendControllers,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'suspend during an in-flight probe prevents connected and subscribing',
    build: () {
      _probeCompleters.clear();
      final Completer<ServerInfo> probe = Completer<ServerInfo>();
      _probeCompleters.add(probe);
      when(() => repository.getInfo()).thenAnswer((_) => probe.future);
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      final Future<void> pending = cubit.connect();
      await cubit.suspend();
      _probeCompleters.single.complete(info);
      await pending;
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.suspended),
    ],
    verify: (_) {
      verifyNever(() => repository.events(since: any(named: 'since')));
      verifyNever(() => repository.health());
      expect(_suspendSinceValues, isEmpty);
    },
    tearDown: _closeSuspendControllers,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'resume re-probes and resubscribes from the last seq',
    build: () {
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      _suspendControllers.first.add(
        RunStarted(at: at, seq: 7, runId: 'run-1', profile: 'assistant'),
      );
      await pumpEventQueue();
      await cubit.suspend();
      await cubit.resume();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.connected)
          .having((s) => s.events, 'events', hasLength(1)),
      _hasStatus(ConnectionStatus.suspended),
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
    ],
    verify: (_) {
      expect(_suspendSinceValues, <int?>[0, 7]);
      verify(() => repository.getInfo()).called(2);
    },
    tearDown: _closeSuspendControllers,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'resume without suspend is a no-op',
    build: () {
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      await cubit.resume();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
    ],
    verify: (_) {
      verify(() => repository.getInfo()).called(1);
      verify(() => repository.events(since: 0)).called(1);
    },
    tearDown: _closeSuspendControllers,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'suspend and resume after server.shutdown resurrect nothing',
    build: () {
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      _suspendControllers.first.add(ServerShutdown(at: at));
      await pumpEventQueue();
      await cubit.suspend();
      await cubit.resume();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.shuttingDown),
    ],
    verify: (_) {
      expect(_suspendSinceValues, <int?>[0]);
      verify(() => repository.getInfo()).called(1);
      verify(() => repository.events(since: 0)).called(1);
    },
    tearDown: _closeSuspendControllers,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'a stream done after suspend does not resubscribe',
    build: () {
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      await cubit.suspend();
      await _suspendControllers.first.close();
      await pumpEventQueue();
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.suspended),
    ],
    verify: (_) {
      expect(_suspendSinceValues, <int?>[0]);
      verify(() => repository.events(since: 0)).called(1);
    },
    tearDown: _closeSuspendControllers,
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'a resume during a pending suspend cancel is not overwritten',
    build: () {
      _stubGatedEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      await cubit.connect();
      final Future<void> suspending = cubit.suspend();
      await cubit.resume();
      _gatedCancelCompleters.single.complete();
      await suspending;
      // Snapshot before blocTest closes the cubit, whose close() would
      // cancel the live subscription and mask this assertion.
      _gatedCancelledAtActEnd
        ..clear()
        ..add(_gatedStreams.first.subscription?.cancelled)
        ..add(_gatedStreams.last.subscription?.cancelled);
      _gatedStreams.last.add(
        RunStarted(at: at, seq: 7, runId: 'run-1', profile: 'assistant'),
      );
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.connected),
      _hasStatus(ConnectionStatus.connected)
          .having((s) => s.events, 'events', hasLength(1)),
    ],
    verify: (_) {
      expect(_gatedSinceValues, <int?>[0, 0]);
      expect(_gatedStreams, hasLength(2));
      expect(_gatedCancelledAtActEnd, <bool?>[true, false]);
      verify(() => repository.getInfo()).called(2);
    },
  );

  blocTest<ConnectionCubit, ConnectionSnapshot>(
    'a probe error after suspend stays suspended',
    build: () {
      _probeCompleters.clear();
      final Completer<ServerInfo> probe = Completer<ServerInfo>();
      _probeCompleters.add(probe);
      when(() => repository.getInfo()).thenAnswer((_) => probe.future);
      _stubFreshEvents(repository);
      return ConnectionCubit(repository, bus);
    },
    act: (ConnectionCubit cubit) async {
      final Future<void> pending = cubit.connect();
      await cubit.suspend();
      _probeCompleters.single.completeError(
        const ConnectionFailure('daemon down'),
      );
      await pending;
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      _hasStatus(ConnectionStatus.connecting),
      _hasStatus(ConnectionStatus.suspended),
    ],
    verify: (_) {
      verifyNever(() => repository.events(since: any(named: 'since')));
      verifyNever(() => repository.health());
      expect(_suspendSinceValues, isEmpty);
    },
    tearDown: _closeSuspendControllers,
  );
}

final StreamController<AgentEvent> _shutdownController =
    StreamController<AgentEvent>();

final List<StreamController<AgentEvent>> _dropControllers =
    <StreamController<AgentEvent>>[];

final List<int?> _sinceValues = <int?>[];

final List<StreamController<AgentEvent>> _suspendControllers =
    <StreamController<AgentEvent>>[];

final List<StreamController<AgentEvent>> _suspendCancelled =
    <StreamController<AgentEvent>>[];

final List<int?> _suspendSinceValues = <int?>[];

final List<Completer<ServerInfo>> _probeCompleters = <Completer<ServerInfo>>[];

void _stubFreshEvents(_MockConnectionRepository repository) {
  _suspendControllers.clear();
  _suspendCancelled.clear();
  _suspendSinceValues.clear();
  when(() => repository.events(since: any(named: 'since')))
      .thenAnswer((Invocation invocation) {
        _suspendSinceValues.add(invocation.namedArguments[#since] as int?);
        final StreamController<AgentEvent> controller =
            StreamController<AgentEvent>();
        controller.onCancel = () {
          _suspendCancelled.add(controller);
        };
        _suspendControllers.add(controller);
        return controller.stream;
      });
}

Future<void> _closeSuspendControllers() async {
  for (final StreamController<AgentEvent> controller in _suspendControllers) {
    await controller.close();
  }
}

final List<_GatedEventStream> _gatedStreams = <_GatedEventStream>[];

final List<int?> _gatedSinceValues = <int?>[];

final List<Completer<void>> _gatedCancelCompleters = <Completer<void>>[];

final List<bool?> _gatedCancelledAtActEnd = <bool?>[];

void _stubGatedEvents(_MockConnectionRepository repository) {
  _gatedStreams.clear();
  _gatedSinceValues.clear();
  _gatedCancelCompleters.clear();
  _gatedCancelledAtActEnd.clear();
  when(() => repository.events(since: any(named: 'since')))
      .thenAnswer((Invocation invocation) {
        _gatedSinceValues.add(invocation.namedArguments[#since] as int?);
        final Completer<void>? gate = _gatedStreams.isEmpty
            ? Completer<void>()
            : null;
        if (gate != null) {
          _gatedCancelCompleters.add(gate);
        }
        final _GatedEventStream stream = _GatedEventStream(gate);
        _gatedStreams.add(stream);
        return stream;
      });
}

// Gates the first subscription's cancel future so a test can hold suspend()
// in flight across a resume() and release it deterministically; later
// subscriptions cancel immediately so closing the cubit never hangs.
final class _GatedEventStream extends Stream<AgentEvent> {
  new(this._cancelGate);

  final Completer<void>? _cancelGate;

  _GatedSubscription? subscription;

  @override
  StreamSubscription<AgentEvent> listen(
    void Function(AgentEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final _GatedSubscription created = _GatedSubscription(_cancelGate, onData);
    subscription = created;
    return created;
  }

  void add(AgentEvent event) {
    subscription?._deliver(event);
  }
}

final class _GatedSubscription implements StreamSubscription<AgentEvent> {
  new(this._cancelGate, this._dataHandler);

  final Completer<void>? _cancelGate;
  void Function(AgentEvent event)? _dataHandler;

  bool cancelled = false;
  bool _paused = false;

  @override
  Future<void> cancel() {
    cancelled = true;
    return _cancelGate?.future ?? Future<void>.value();
  }

  void _deliver(AgentEvent event) {
    if (cancelled) {
      return;
    }
    _dataHandler?.call(event);
  }

  @override
  void onData(void Function(AgentEvent event)? handler) {
    _dataHandler = handler;
  }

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

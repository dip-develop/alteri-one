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
}

final StreamController<AgentEvent> _shutdownController =
    StreamController<AgentEvent>();

final List<StreamController<AgentEvent>> _dropControllers =
    <StreamController<AgentEvent>>[];

final List<int?> _sinceValues = <int?>[];

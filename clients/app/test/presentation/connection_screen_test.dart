// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/connection_repository.dart';
import 'package:alteri_one_app/domain/connection_error.dart';
import 'package:alteri_one_app/presentation/connection/connection_cubit.dart';
import 'package:alteri_one_app/presentation/connection/connection_screen.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _FakeConnectionRepository implements ConnectionRepository {
  new(this._base);
  final Uri _base;
  final StreamController<AgentEvent> _events =
      StreamController<AgentEvent>.broadcast();

  @override
  Uri get baseUrl => _base;

  @override
  Future<ServerInfo> getInfo() async => ServerInfo(
    protocolVersion: 1,
    sdk: '3.14.0',
    capabilities: const <String>['sse'],
  );

  @override
  void verifyVersion(ServerInfo info) {}

  @override
  Future<String> health() async => 'ok';

  @override
  Stream<AgentEvent> events({int? since}) => _events.stream;
}

final class _FailingConnectionRepository implements ConnectionRepository {
  new(this._base);

  final Uri _base;

  @override
  Uri get baseUrl => _base;

  @override
  Future<ServerInfo> getInfo() =>
      Future<ServerInfo>.error(const ConnectionFailure('daemon down'));

  @override
  void verifyVersion(ServerInfo info) {}

  @override
  Future<String> health() async => 'ok';

  @override
  Stream<AgentEvent> events({int? since}) => const Stream<AgentEvent>.empty();
}

void main() {
  testWidgets('shows the connecting status, base URL, and copy action', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final ConnectionCubit cubit = ConnectionCubit(
      _FakeConnectionRepository(Uri.parse('http://127.0.0.1:4242')),
      bus,
    );
    addTearDown(cubit.close);
    addTearDown(bus.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: BlocProvider<ConnectionCubit>.value(
            value: cubit,
            child: const ConnectionScreen(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Connecting'), findsOneWidget);
    expect(find.textContaining('http://127.0.0.1:4242'), findsOneWidget);
    expect(find.text('Copy diagnostics'), findsOneWidget);
  });

  testWidgets('an unavailable probe shows the Retry action', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final ConnectionCubit cubit = ConnectionCubit(
      _FailingConnectionRepository(Uri.parse('http://127.0.0.1:4242')),
      bus,
    );
    addTearDown(cubit.close);
    addTearDown(bus.close);
    await cubit.connect();

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: BlocProvider<ConnectionCubit>.value(
            value: cubit,
            child: const ConnectionScreen(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Unavailable'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('a suspended connection shows the Suspended status', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final _FakeConnectionRepository repository = _FakeConnectionRepository(
      Uri.parse('http://127.0.0.1:4242'),
    );
    final ConnectionCubit cubit = ConnectionCubit(repository, bus);
    addTearDown(cubit.close);
    addTearDown(bus.close);
    addTearDown(repository._events.close);
    // The broadcast subscription cancel only completes on the real event
    // loop, not in the testWidgets fake-async zone.
    await tester.runAsync(() async {
      await cubit.connect();
      await cubit.suspend();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: BlocProvider<ConnectionCubit>.value(
            value: cubit,
            child: const ConnectionScreen(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Suspended'), findsOneWidget);
  });
}

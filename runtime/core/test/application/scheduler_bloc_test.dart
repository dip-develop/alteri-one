// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The scheduler's schedule evaluation and missed-run-at-startup
/// (docs/spec/domain.md, sections 8.7 and 8.10; docs/plan/M9.md Step 3).
library;

import 'dart:async';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// A [TriggerRunStarterPort] that records each start.
final class _RecordingStarter implements TriggerRunStarterPort {
  final List<({String triggerId, String profile, String input, RunMode mode})>
  starts = [];

  @override
  Future<void> start({
    required String triggerId,
    required String profile,
    required String input,
    required RunMode mode,
  }) async {
    starts.add((
      triggerId: triggerId,
      profile: profile,
      input: input,
      mode: mode,
    ));
  }
}

/// A [TriggerRunStarterPort] that blocks in [gate] so a test can hold the
/// scheduler inside a tick.
final class _BlockingStarter implements TriggerRunStarterPort {
  new(this.gate);

  final Completer<void> gate;
  final Completer<void> entered = Completer<void>();
  int calls = 0;

  @override
  Future<void> start({
    required String triggerId,
    required String profile,
    required String input,
    required RunMode mode,
  }) async {
    calls++;
    if (!entered.isCompleted) entered.complete();
    await gate.future;
  }
}

/// An in-memory [TriggerStorePort].
final class _FakeStore implements TriggerStorePort {
  final Map<String, TriggerFireRecord> _data = {};

  @override
  Future<TriggerFireRecord?> read(String id) async => _data[id];

  @override
  Future<void> write(
    String id, {
    DateTime? lastFired,
    DateTime? nextFire,
  }) async {
    _data[id] = TriggerFireRecord(lastFired, nextFire);
  }

  @override
  Future<Map<String, TriggerFireRecord>> all() async => Map.unmodifiable(_data);
}

TriggerSpec _cronSpec(String id, {RunMode mode = RunMode.resident}) =>
    TriggerSpec(id: id, profile: 'assistant', cron: '0 9 * * *', mode: mode);

void main() {
  setUp(applyBlocDefaults);

  // A fixed clock: 2026-03-10 10:15, so the 09:00 slot is already past.
  final now = DateTime(2026, 3, 10, 10, 15);

  Future<void> drain(SchedulerBloc bloc) =>
      bloc.stream.firstWhere((state) => state.lastTick != null);

  group('SchedulerBloc', () {
    test('a due trigger starts a run in the trigger mode', () async {
      final store = _FakeStore();
      await store.write('daily', nextFire: DateTime(2026, 3, 10, 9));
      final starter = _RecordingStarter();
      final bloc = SchedulerBloc(store: store, starter: starter)
        ..useClock(() => now)
        ..useTriggers([_cronSpec('daily')]);
      addTearDown(bloc.close);

      bloc.add(SchedulerTickEvent(now));
      await drain(bloc);

      expect(starter.starts, hasLength(1));
      expect(starter.starts.single.profile, 'assistant');
      expect(starter.starts.single.mode, RunMode.resident);
    });

    test('a not-due trigger does not start a run', () async {
      final store = _FakeStore();
      await store.write('daily', nextFire: DateTime(2026, 3, 11, 9));
      final starter = _RecordingStarter();
      final bloc = SchedulerBloc(store: store, starter: starter)
        ..useClock(() => now)
        ..useTriggers([_cronSpec('daily')]);
      addTearDown(bloc.close);

      bloc.add(SchedulerTickEvent(now));
      await drain(bloc);

      expect(starter.starts, isEmpty);
    });

    test('a tick is dropped while the previous one is still running', () async {
      final store = _FakeStore();
      await store.write('daily', nextFire: DateTime(2026, 3, 10, 9));
      final gate = Completer<void>();
      final starter = _BlockingStarter(gate);
      final bloc = SchedulerBloc(store: store, starter: starter)
        ..useClock(() => now)
        ..useTriggers([_cronSpec('daily')]);
      addTearDown(bloc.close);

      bloc.add(SchedulerTickEvent(now));
      await starter.entered.future;
      // The first tick is still in flight: this one must be dropped.
      bloc.add(SchedulerTickEvent(now));
      gate.complete();
      await drain(bloc);

      // Only the first tick started a run; the second was dropped.
      expect(starter.calls, 1);
    });

    test('a missed run fires exactly once at startup', () async {
      final store = _FakeStore();
      await store.write('daily', nextFire: DateTime(2026, 3, 10, 9));
      final starter = _RecordingStarter();
      var clockNow = now;
      final bloc = SchedulerBloc(store: store, starter: starter)
        ..useClock(() => clockNow)
        ..useTriggers([_cronSpec('daily')]);
      addTearDown(bloc.close);

      bloc.add(const SchedulerStartedEvent());
      await drain(bloc);
      expect(starter.starts, hasLength(1));

      // Advance the clock before the follow-up tick so the "advanced past now"
      // check is real: the next-fire (03-11 09:00) was written past the
      // original now, and at 11:15 it is still in the future, so the missed
      // slot is not replayed.
      clockNow = now.add(const Duration(hours: 1));
      bloc.add(SchedulerTickEvent(clockNow));
      await drain(bloc);
      expect(starter.starts, hasLength(1));
    });

    test('persists lastFired and the next fire after a run', () async {
      final store = _FakeStore();
      await store.write('daily', nextFire: DateTime(2026, 3, 10, 9));
      final starter = _RecordingStarter();
      final bloc = SchedulerBloc(store: store, starter: starter)
        ..useClock(() => now)
        ..useTriggers([_cronSpec('daily')]);
      addTearDown(bloc.close);

      bloc.add(SchedulerTickEvent(now));
      await drain(bloc);

      final record = await store.read('daily');
      expect(record, isNotNull);
      expect(record!.lastFired, now);
      // The next 09:00 after 10:15 is the following day.
      expect(record.nextFire, DateTime(2026, 3, 11, 9));
    });

    test('a never-scheduled trigger is scheduled without firing', () async {
      final store = _FakeStore();
      final starter = _RecordingStarter();
      final bloc = SchedulerBloc(store: store, starter: starter)
        ..useClock(() => now)
        ..useTriggers([_cronSpec('daily')]);
      addTearDown(bloc.close);

      bloc.add(SchedulerTickEvent(now));
      await drain(bloc);

      // No run yet: the first next-fire is set for the next 09:00.
      expect(starter.starts, isEmpty);
      final record = await store.read('daily');
      expect(record!.lastFired, isNull);
      expect(record.nextFire, DateTime(2026, 3, 11, 9));
    });
  });
}

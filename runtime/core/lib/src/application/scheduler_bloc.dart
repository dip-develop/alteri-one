// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:injectable/injectable.dart';

import '../domain/ports/trigger_run_starter_port.dart';
import '../domain/ports/trigger_store_port.dart';
import '../domain/schedule.dart';
import 'config/trigger_config_loader.dart';

/// State of [SchedulerBloc].
final class SchedulerState(
  /// When the last processed tick fired; null before the first one.
  final DateTime? lastTick,
) {
  /// The state before any tick.
  factory initial() => SchedulerState(null);

  /// Copies the state with a replaced `lastTick`.
  SchedulerState withLastTick(DateTime value) => SchedulerState(value);
}

/// Base event of [SchedulerBloc].
sealed class SchedulerEvent {
  const new();
}

/// The scheduler started; a trigger whose next-fire is in the past produces
/// exactly one run (missed-run collapse, docs/spec/domain.md, section 8.7).
final class SchedulerStartedEvent extends SchedulerEvent {
  /// Creates the event.
  const new();
}

/// A schedule tick fired (docs/spec/domain.md, section 8.10).
final class SchedulerTickEvent extends SchedulerEvent {
  /// Creates the event.
  const new(this.at);

  /// When the tick fired.
  final DateTime at;
}

/// Schedule ticks. The `droppable` transformer skips a tick while the
/// previous one is still being processed (docs/spec/domain.md, 8.10).
///
/// On each tick the bloc reads each schedule trigger's persisted next-fire,
/// fires the due ones through [TriggerRunStarterPort] in the trigger's mode,
/// and persists the new last-fire/next-fire through [TriggerStorePort]. The
/// bloc holds no policy and no storage: it calls the ports
/// (runtime/core/AGENTS.md, section 8.10 rule 1).
@lazySingleton
class SchedulerBloc extends Bloc<SchedulerEvent, SchedulerState> {
  /// Creates the bloc over [store] and [starter].
  // The named parameters keep their public names, so they are not initializing
  // formals.
  new({
    required TriggerStorePort store,
    required TriggerRunStarterPort starter,
    // ignore: prefer_initializing_formals
  }) : _store = store,
       // ignore: prefer_initializing_formals
       _starter = starter,
       super(SchedulerState.initial()) {
    on<SchedulerStartedEvent>(_onStarted, transformer: droppable());
    on<SchedulerTickEvent>(_onTick, transformer: droppable());
  }

  final TriggerStorePort _store;
  final TriggerRunStarterPort _starter;

  /// The current time; a test replaces it with a fixed clock via [useClock]
  /// (docs/plan/M9.md Step 3).
  DateTime Function() _clock = DateTime.now;

  /// Replaces the clock the scheduler reads the current time from.
  void useClock(DateTime Function() clock) => _clock = clock;

  /// The schedule triggers the daemon loaded; empty until [useTriggers].
  List<TriggerSpec> _triggers = const [];

  /// Installs the schedule triggers the scheduler evaluates. The daemon calls
  /// this after resolving the bloc (the same hand-off shape the extensions
  /// bloc uses for its config blocks).
  void useTriggers(List<TriggerSpec> triggers) => _triggers = triggers;

  Future<void> _onStarted(
    SchedulerStartedEvent event,
    Emitter<SchedulerState> emit,
  ) => _evaluate(emit, lastTick: _clock());

  Future<void> _onTick(
    SchedulerTickEvent event,
    Emitter<SchedulerState> emit,
  ) => _evaluate(emit, lastTick: event.at);

  Future<void> _evaluate(
    Emitter<SchedulerState> emit, {
    required DateTime lastTick,
  }) async {
    final now = _clock();
    for (final spec in _triggers) {
      if (!spec.enabled) continue;
      // Webhook triggers fire on an HTTP request (Step 5), not on a tick.
      if (spec.cron == null && spec.interval == null) continue;
      final record = await _store.read(spec.id);
      final nextFire = record?.nextFire;
      // A trigger with no record has never been scheduled: set its first
      // next-fire without firing, so a freshly created trigger does not run
      // the instant the daemon starts.
      if (nextFire == null) {
        await _store.write(spec.id, nextFire: _nextFire(spec, now));
        continue;
      }
      // Not due yet.
      if (nextFire.isAfter(now)) continue;
      // Due (including a slot missed while the daemon was down): fire exactly
      // once, then schedule forward past now so the missed slot is not
      // replayed (section 8.7).
      await _starter.start(
        triggerId: spec.id,
        profile: spec.profile,
        input: _inputFor(spec),
        mode: spec.mode,
      );
      await _store.write(
        spec.id,
        lastFired: now,
        nextFire: _nextFire(spec, now),
      );
    }
    emit(state.withLastTick(lastTick));
  }

  static DateTime _nextFire(TriggerSpec spec, DateTime now) {
    final cron = spec.cron;
    if (cron != null) return nextCronFire(cron, now);
    return nextIntervalFire(spec.interval!, now);
  }

  static String _inputFor(TriggerSpec spec) =>
      'Scheduled run for trigger "${spec.id}"';
}

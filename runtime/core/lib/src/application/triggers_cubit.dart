// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:bloc/bloc.dart';
import 'package:injectable/injectable.dart';

import '../domain/ports/trigger_rejection_store_port.dart';
import '../domain/ports/trigger_run_starter_port.dart';
import '../domain/run.dart';
import '../domain/trigger.dart';
import 'config/trigger_config_loader.dart';

/// Status of one trigger.
final class TriggerStatus(
  /// Whether the trigger may fire.
  final bool enabled,

  /// When the trigger last fired; null if it never did.
  final DateTime? lastFired,
) {
  /// The disabled, never-fired status.
  factory initial() => TriggerStatus(false, null);

  /// Copies the status with replaced fields.
  TriggerStatus copyWith({bool? enabled, DateTime? lastFired}) =>
      TriggerStatus(enabled ?? this.enabled, lastFired ?? this.lastFired);
}

/// State of [TriggersCubit].
final class TriggersState(
  /// Trigger status by trigger id.
  final Map<String, TriggerStatus> triggers,

  /// Rejected events, oldest first (the cubit's rejection log).
  final List<TriggerRejection> rejections,
) {
  /// The state with no triggers.
  factory empty() => TriggersState(const {}, const <TriggerRejection>[]);

  /// Copies the state with a replaced trigger map.
  TriggersState withTriggers(Map<String, TriggerStatus> value) =>
      TriggersState(value, rejections);

  /// Copies the state with [rejection] appended to the log.
  TriggersState withRejection(TriggerRejection rejection) =>
      TriggersState(triggers, [...rejections, rejection]);
}

/// Enabled flags, last-firing times, and loop protection of triggers
/// (docs/spec/domain.md, sections 8.7 and 8.10).
///
/// A trigger event is admitted only when it is within the chain depth limit and
/// within the trigger's `max_per_hour`; otherwise it is rejected and recorded
/// in [TriggersState.rejections] and no run starts. An admitted event starts a
/// run through [TriggerRunStarterPort] in the trigger's mode and yields the
/// `depth + 1` event the run emits in the same chain. The cubit holds no policy
/// and no storage: it calls the port (runtime/core/AGENTS.md, section 8.10
/// rule 1).
@lazySingleton
class TriggersCubit extends Cubit<TriggersState> {
  /// Creates the cubit over [starter] (the run seam the daemon adapts to the
  /// run registry).
  new({
    required TriggerRunStarterPort starter,
    // The named parameter keeps its public name, so it is not an initializing
    // formal.
    // ignore: prefer_initializing_formals
  }) : _starter = starter,
       super(TriggersState.empty());

  final TriggerRunStarterPort _starter;

  /// The current time; a test replaces it with a fixed clock via [useClock]
  /// (docs/plan/M9.md Step 4).
  DateTime Function() _clock = DateTime.now;

  /// Replaces the clock the rate window reads the current time from.
  void useClock(DateTime Function() clock) => _clock = clock;

  /// The rejection log the cubit persists to; `null` until
  /// [useRejectionStore]. The daemon installs the Hive-backed store.
  TriggerRejectionStorePort? _rejectionStore;

  /// Installs the rejection log store the cubit appends to.
  void useRejectionStore(TriggerRejectionStorePort? store) =>
      _rejectionStore = store;

  /// The trigger specs the daemon loaded, keyed by id; empty until
  /// [useTriggers]. A spec supplies the profile, mode, and `max_per_hour` an
  /// event is admitted against.
  final Map<String, TriggerSpec> _specs = {};

  /// Installs the trigger specs the cubit admits events for and seeds
  /// [TriggersState.rejections] from the durable log. The daemon calls this
  /// after resolving the cubit (the same hand-off shape the scheduler bloc
  /// uses).
  ///
  /// A rejection can arrive while the seed read is pending; the seeded records
  /// are merged with the current log rather than replacing it, so that
  /// rejection is kept. A store read failure is swallowed and leaves the
  /// in-memory log untouched: a missing rejection history must not prevent the
  /// daemon from starting or change admission.
  Future<void> useTriggers(List<TriggerSpec> triggers) async {
    _specs
      ..clear()
      ..addEntries(triggers.map((spec) => MapEntry(spec.id, spec)));
    final store = _rejectionStore;
    if (store == null) return;
    final List<TriggerRejection> seeded;
    try {
      seeded = await store.recent();
    } on Object {
      return;
    }
    emit(
      TriggersState(state.triggers, _mergeRejections(seeded, state.rejections)),
    );
  }

  /// The seeded log followed by every current record it does not already
  /// contain, so an arrival during the seed is kept and a re-seed does not
  /// duplicate a record.
  static List<TriggerRejection> _mergeRejections(
    List<TriggerRejection> seeded,
    List<TriggerRejection> current,
  ) {
    final merged = [...seeded];
    final seen = {for (final rejection in seeded) _identity(rejection)};
    for (final rejection in current) {
      if (seen.add(_identity(rejection))) merged.add(rejection);
    }
    return merged;
  }

  /// Stable identity of one rejection, used only to merge a re-seed.
  static String _identity(TriggerRejection rejection) =>
      '${rejection.triggerId}\u0000${rejection.chainId}\u0000'
      '${rejection.depth}\u0000${rejection.reason.name}\u0000'
      '${rejection.at.toUtc().microsecondsSinceEpoch}';

  /// Fire timestamps within the sliding hour window, per trigger id.
  final Map<String, List<DateTime>> _fireTimes = {};

  /// Registers a trigger; new triggers start disabled.
  void register(String id) {
    if (state.triggers.containsKey(id)) {
      return;
    }
    emit(state.withTriggers({...state.triggers, id: TriggerStatus.initial()}));
  }

  /// Enables or disables a registered trigger.
  void setEnabled(String id, bool enabled) {
    final status = state.triggers[id];
    if (status == null) {
      return;
    }
    emit(
      state.withTriggers({
        ...state.triggers,
        id: status.copyWith(enabled: enabled),
      }),
    );
  }

  /// Records that a trigger fired.
  void fired(String id, DateTime at) {
    final status = state.triggers[id];
    if (status == null || !status.enabled) {
      return;
    }
    emit(
      state.withTriggers({
        ...state.triggers,
        id: status.copyWith(lastFired: at),
      }),
    );
  }

  /// Admits [event] for [triggerId], starting a run when it is within the depth
  /// limit and the trigger's rate limit, and returning the `depth + 1` event
  /// the run emits in the same chain.
  ///
  /// Returns `null` and records a [TriggerRejection] when the trigger is
  /// disabled, the event is at or over the depth limit, or it would exceed
  /// `max_per_hour`; no run starts in that case. [profile] and [input] are the
  /// run's profile and prompt; the run's mode comes from the trigger spec
  /// (resident by default).
  Future<TriggerEvent?> handle(
    TriggerEvent event, {
    required String triggerId,
    required String profile,
    required String input,
  }) async {
    final now = _clock();
    if (state.triggers[triggerId]?.enabled == false) {
      await _reject(triggerId, event, TriggerRejectionReason.disabled, now);
      return null;
    }
    if (!event.withinDepth()) {
      await _reject(
        triggerId,
        event,
        TriggerRejectionReason.depthExceeded,
        now,
      );
      return null;
    }
    final spec = _specs[triggerId];
    if (spec != null && !_withinRateLimit(triggerId, spec.maxPerHour, now)) {
      await _reject(triggerId, event, TriggerRejectionReason.rateLimited, now);
      return null;
    }
    // A fire attempt consumes budget even if `starter.start` throws (deliberate).
    _recordFire(triggerId, now);
    await _starter.start(
      triggerId: triggerId,
      profile: profile,
      input: input,
      mode: spec?.mode ?? RunMode.resident,
    );
    fired(triggerId, now);
    return event.next();
  }

  bool _withinRateLimit(String triggerId, int? maxPerHour, DateTime now) {
    if (maxPerHour == null) return true;
    final windowStart = now.subtract(const Duration(hours: 1));
    final recent = _fireTimes[triggerId]
        ?.where((at) => at.isAfter(windowStart))
        .length;
    return (recent ?? 0) < maxPerHour;
  }

  void _recordFire(String triggerId, DateTime now) {
    final windowStart = now.subtract(const Duration(hours: 1));
    final times = _fireTimes.putIfAbsent(triggerId, () => <DateTime>[])
      ..removeWhere((at) => !at.isAfter(windowStart));
    times.add(now);
  }

  Future<void> _reject(
    String triggerId,
    TriggerEvent event,
    TriggerRejectionReason reason,
    DateTime at,
  ) async {
    final rejection = TriggerRejection(
      triggerId,
      event.chainId,
      event.depth,
      reason,
      at,
    );
    // The observable log updates first, so a store failure cannot hide the
    // rejection from the running daemon (ADR-0047).
    emit(state.withRejection(rejection));
    final store = _rejectionStore;
    if (store == null) return;
    try {
      await store.append(rejection);
    } on Object {
      // Persistence is best-effort: a rejection must never become a run and a
      // failed write must not escape the admission path (ADR-0047).
    }
  }
}

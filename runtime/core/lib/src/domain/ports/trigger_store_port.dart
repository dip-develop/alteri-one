// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The last-fire and next-fire record of one trigger
/// (docs/spec/domain.md, section 8.7; docs/spikes/m9-triggers-services.md).
///
/// A pure value: the persistence adapter stores it as JSON and the scheduler
/// reads it to decide whether a trigger is due. A `null` [nextFire] means the
/// trigger has never been scheduled.
final class TriggerFireRecord(
  /// When the trigger last fired; `null` if it never did.
  final DateTime? lastFired,

  /// When the trigger is next due; `null` if it has never been scheduled.
  final DateTime? nextFire,
) {
  /// Copies the record with replaced fields.
  TriggerFireRecord copyWith({DateTime? lastFired, DateTime? nextFire}) =>
      TriggerFireRecord(lastFired ?? this.lastFired, nextFire ?? this.nextFire);
}

/// Persistence of a trigger's last-fire and next-fire times
/// (docs/spikes/m9-triggers-services.md, decision 1).
///
/// The daemon owns the box and adapts this port to it, the same hand-off shape
/// used for the journal, so the scheduler holds no `dart:io` and no Hive. A
/// [write] is flushed to the backend before it returns, so a crash cannot
/// replay a fired slot.
abstract interface class TriggerStorePort {
  /// Returns the record of trigger [id], or `null` when it has none.
  Future<TriggerFireRecord?> read(String id);

  /// Writes the record of trigger [id] and flushes it before returning.
  Future<void> write(String id, {DateTime? lastFired, DateTime? nextFire});

  /// Returns every trigger's record, keyed by trigger id.
  Future<Map<String, TriggerFireRecord>> all();
}

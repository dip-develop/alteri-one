// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:hive_ce/hive.dart';

import '../../domain/ports/trigger_store_port.dart';

/// Hive-backed implementation of [TriggerStorePort]
/// (docs/spikes/m9-triggers-services.md, decision 1; docs/spec/storage.md,
/// section 15.1).
///
/// One `triggers` box holds one JSON record per trigger, keyed `trig:{id}` and
/// shaped `{v, lastFired, nextFire}` (ISO-8601 UTC strings). It opens and
/// flushes with the same `Hive.openBox` / `box.flush()` pattern the journal
/// uses (`hive_journal.dart`), so recovery is the existing one: the lock file
/// is checked before any box opens (section 15.3), and a write reaches the
/// backend before the scheduler advances the next-fire.
final class HiveTriggerStore implements TriggerStorePort {
  new _(this._box);

  /// The key prefix of a trigger record.
  static const String _prefix = 'trig:';

  final Box<String> _box;

  /// Opens (or creates) the `triggers` box stored under [directory].
  static Future<HiveTriggerStore> open(String directory) async {
    Hive.init(directory);
    final box = await Hive.openBox<String>('triggers');
    return HiveTriggerStore._(box);
  }

  /// Closes the box, flushing any pending writes.
  Future<void> close() => _box.close();

  @override
  Future<TriggerFireRecord?> read(String id) async {
    final raw = _box.get('$_prefix$id');
    if (raw == null) return null;
    return _decode(jsonDecode(raw) as Map<String, dynamic>);
  }

  @override
  Future<void> write(
    String id, {
    DateTime? lastFired,
    DateTime? nextFire,
  }) async {
    final record = <String, Object?>{
      'v': 1,
      'lastFired': lastFired?.toUtc().toIso8601String(),
      'nextFire': nextFire?.toUtc().toIso8601String(),
    };
    await _box.put('$_prefix$id', jsonEncode(record));
    // The next-fire must reach the disk before the scheduler advances, so a
    // crash cannot replay a fired slot (section 8.7).
    await _box.flush();
  }

  @override
  Future<Map<String, TriggerFireRecord>> all() async {
    final result = <String, TriggerFireRecord>{};
    for (final key in _box.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(_prefix)) continue;
      final raw = _box.get(keyStr);
      if (raw == null) continue;
      result[keyStr.substring(_prefix.length)] = _decode(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    }
    return result;
  }

  static TriggerFireRecord _decode(Map<String, dynamic> json) {
    // A record written before the version field existed (or with an explicit
    // null `v`) is v1; any other value is a schema this code cannot read.
    final v = json['v'] ?? 1;
    if (v != 1) {
      throw StateError('unsupported trigger record version $v');
    }
    final lastFired = json['lastFired'] as String?;
    final nextFire = json['nextFire'] as String?;
    return TriggerFireRecord(
      lastFired == null ? null : DateTime.parse(lastFired),
      nextFire == null ? null : DateTime.parse(nextFire),
    );
  }
}

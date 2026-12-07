// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:hive_ce/hive.dart';

import '../../domain/ports/trigger_rejection_store_port.dart';
import '../../domain/trigger.dart';

/// Hive-backed implementation of [TriggerRejectionStorePort]
/// (docs/spec/storage.md, sections 15.1 and 15.3; ADR-0047).
///
/// One `rejections` box holds the rejection log, keyed
/// `rej:{triggerId}:{epochMicros}` and shaped `{v, triggerId, chainId, depth,
/// reason, at}`. It opens and flushes with the same `Hive.openBox` /
/// `box.flush()` pattern the journal uses (`hive_journal.dart`), so recovery is
/// the existing one: the lock file is checked before any box opens (section
/// 15.3). The box is a bounded ring of the newest
/// [TriggerRejectionStorePort.retention] records per trigger. Trigger ids are
/// unconstrained, so a key prefix cannot tell trigger `a` from trigger `a:b`;
/// reads and eviction match the decoded record's `triggerId` instead. A record
/// that does not decode is skipped, because the log is observability and one
/// bad record must not break startup.
final class HiveTriggerRejectionStore implements TriggerRejectionStorePort {
  new _(this._box);

  /// The key prefix of a rejection record.
  static const String _prefix = 'rej:';

  final Box<String> _box;

  /// Opens (or creates) the `rejections` box stored under [directory].
  static Future<HiveTriggerRejectionStore> open(String directory) async {
    Hive.init(directory);
    final box = await Hive.openBox<String>('rejections');
    return HiveTriggerRejectionStore._(box);
  }

  /// Closes the box, flushing any pending writes.
  Future<void> close() => _box.close();

  @override
  Future<void> append(TriggerRejection rejection) async {
    // Values are flushed per append so a rejection survives a restart, the same
    // durability the trigger store gives a next-fire (section 15.2).
    await _box.put(_uniqueKey(rejection), jsonEncode(rejection.toJson()));
    await _evictOverflow(rejection.triggerId);
    await _box.flush();
  }

  @override
  Future<List<TriggerRejection>> recent({
    int limit = TriggerRejectionStorePort.retention,
  }) => _read(triggerId: null, limit: limit);

  @override
  Future<List<TriggerRejection>> forTrigger(
    String id, {
    int limit = TriggerRejectionStorePort.retention,
  }) => _read(triggerId: id, limit: limit);

  /// Reads the newest [limit] records (of [triggerId] when given), oldest
  /// first, skipping any record that does not decode.
  Future<List<TriggerRejection>> _read({
    required String? triggerId,
    required int limit,
  }) async {
    final entries = <({String key, TriggerRejection rejection})>[];
    for (final key in _box.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(_prefix)) continue;
      final raw = _box.get(keyStr);
      if (raw == null) continue;
      final rejection = _decode(raw);
      if (rejection == null) continue;
      // `a` and `a:b` produce overlapping key prefixes, so the decoded record
      // decides the trigger, never the key (ADR-0047).
      if (triggerId != null && rejection.triggerId != triggerId) continue;
      entries.add((key: keyStr, rejection: rejection));
    }
    entries.sort((a, b) {
      final byTime = a.rejection.at.compareTo(b.rejection.at);
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
    final start = entries.length > limit ? entries.length - limit : 0;
    return [for (final entry in entries.skip(start)) entry.rejection];
  }

  /// Drops the oldest records of [triggerId] beyond the retention bound.
  Future<void> _evictOverflow(String triggerId) async {
    final keys = <String>[];
    for (final key in _box.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(_prefix)) continue;
      final raw = _box.get(keyStr);
      if (raw == null) continue;
      final rejection = _decode(raw);
      if (rejection == null || rejection.triggerId != triggerId) continue;
      keys.add(keyStr);
    }
    final bound = TriggerRejectionStorePort.retention;
    if (keys.length <= bound) return;
    keys.sort();
    await _box.deleteAll(keys.take(keys.length - bound));
  }

  static String _key(TriggerRejection rejection) =>
      '$_prefix${rejection.triggerId}:'
      '${rejection.at.toUtc().microsecondsSinceEpoch}';

  /// The key of [rejection], advanced by a microsecond when another record of
  /// the same trigger already holds that instant. A burst can produce two
  /// rejections within one clock tick, and overwriting one would lose a
  /// rejection the log exists to keep.
  String _uniqueKey(TriggerRejection rejection) {
    final base = _key(rejection);
    if (!_box.containsKey(base)) return base;
    final micros = rejection.at.toUtc().microsecondsSinceEpoch;
    for (var offset = 1; ; offset++) {
      final candidate = '$_prefix${rejection.triggerId}:${micros + offset}';
      if (!_box.containsKey(candidate)) return candidate;
    }
  }

  /// Decodes one record, or returns `null` when it is corrupt or from a newer
  /// schema this code cannot read.
  static TriggerRejection? _decode(String raw) {
    try {
      return TriggerRejection.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    } on ArgumentError {
      // An unknown `reason` name is a bad record, not a fatal error.
      return null;
    }
  }
}

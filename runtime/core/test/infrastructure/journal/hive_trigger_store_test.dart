// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The Hive-backed trigger store
/// (docs/spikes/m9-triggers-services.md, decision 1; docs/spec/storage.md,
/// section 15.1).
library;

import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('HiveTriggerStore', () {
    late Directory dir;
    late HiveTriggerStore store;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hive_trigger_store_');
      store = await HiveTriggerStore.open(dir.path);
    });

    tearDown(() async {
      await store.close();
      await dir.delete(recursive: true);
    });

    test('write and read round-trip the record', () async {
      final lastFired = DateTime.utc(2026, 3, 10, 9);
      final nextFire = DateTime.utc(2026, 3, 11, 9);

      await store.write('daily', lastFired: lastFired, nextFire: nextFire);

      final record = await store.read('daily');
      expect(record, isNotNull);
      expect(record!.lastFired, lastFired);
      expect(record.nextFire, nextFire);
    });

    test('read returns null for an unknown trigger', () async {
      expect(await store.read('missing'), isNull);
    });

    test('a written record survives close and reopen (flush)', () async {
      final lastFired = DateTime.utc(2026, 3, 10, 9);
      final nextFire = DateTime.utc(2026, 3, 11, 9);
      await store.write('daily', lastFired: lastFired, nextFire: nextFire);
      await store.close();
      store = await HiveTriggerStore.open(dir.path);

      final record = await store.read('daily');
      expect(record, isNotNull);
      expect(record!.lastFired, lastFired);
      expect(record.nextFire, nextFire);
    });

    test('all returns every record keyed by trigger id', () async {
      await store.write('a', nextFire: DateTime.utc(2026, 3, 11, 9));
      await store.write('b', nextFire: DateTime.utc(2026, 3, 12, 9));

      final all = await store.all();

      expect(all.keys, containsAll(<String>['a', 'b']));
      expect(all['a']!.nextFire, DateTime.utc(2026, 3, 11, 9));
      expect(all['b']!.nextFire, DateTime.utc(2026, 3, 12, 9));
    });
  });
}

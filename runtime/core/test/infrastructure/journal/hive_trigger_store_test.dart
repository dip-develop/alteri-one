// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The Hive-backed trigger store
/// (docs/spikes/m9-triggers-services.md, decision 1; docs/spec/storage.md,
/// section 15.1).
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:hive_ce/hive.dart';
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

    test('a record without v is read as version 1', () async {
      final box = await Hive.openBox<String>('triggers');
      await box.put(
        'trig:legacy',
        jsonEncode({
          'nextFire': DateTime.utc(2026, 3, 11, 9).toIso8601String(),
        }),
      );

      final record = await store.read('legacy');

      expect(record, isNotNull);
      expect(record!.lastFired, isNull);
      expect(record.nextFire, DateTime.utc(2026, 3, 11, 9));
    });

    test('a record with an explicit null v is read as version 1', () async {
      final box = await Hive.openBox<String>('triggers');
      await box.put(
        'trig:nullv',
        jsonEncode({
          'v': null,
          'lastFired': DateTime.utc(2026, 3, 10, 9).toIso8601String(),
          'nextFire': DateTime.utc(2026, 3, 11, 9).toIso8601String(),
        }),
      );

      final record = await store.read('nullv');

      expect(record, isNotNull);
      expect(record!.lastFired, DateTime.utc(2026, 3, 10, 9));
      expect(record.nextFire, DateTime.utc(2026, 3, 11, 9));
    });

    test('a record with an unsupported version still throws', () async {
      final box = await Hive.openBox<String>('triggers');
      await box.put('trig:future', jsonEncode({'v': 2}));
      await box.put('trig:string', jsonEncode({'v': '1'}));

      await expectLater(store.read('future'), throwsA(isA<StateError>()));
      await expectLater(store.read('string'), throwsA(isA<StateError>()));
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

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The Hive-backed trigger rejection log
/// (docs/spec/storage.md, sections 15.1 and 15.3; ADR-0047).
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:hive_ce/hive.dart';
import 'package:test/test.dart';

TriggerRejection _rejection(
  String triggerId,
  DateTime at, {
  String chainId = 'chain-1',
  int depth = 0,
  TriggerRejectionReason reason = TriggerRejectionReason.rateLimited,
}) => TriggerRejection(triggerId, chainId, depth, reason, at);

void main() {
  group('HiveTriggerRejectionStore', () {
    late Directory dir;
    late HiveTriggerRejectionStore store;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hive_rejections_');
      store = await HiveTriggerRejectionStore.open(dir.path);
    });

    tearDown(() async {
      await store.close();
      await dir.delete(recursive: true);
    });

    test('append and recent round-trip the record', () async {
      final at = DateTime.utc(2026, 3, 10, 9);
      await store.append(
        _rejection(
          'daily',
          at,
          chainId: 'chain-7',
          depth: 3,
          reason: TriggerRejectionReason.depthExceeded,
        ),
      );

      final recent = await store.recent();

      expect(recent, hasLength(1));
      final record = recent.single;
      expect(record.triggerId, 'daily');
      expect(record.chainId, 'chain-7');
      expect(record.depth, 3);
      expect(record.reason, TriggerRejectionReason.depthExceeded);
      expect(record.at, at);
    });

    test('a written record survives close and reopen (flush)', () async {
      final at = DateTime.utc(2026, 3, 10, 9);
      await store.append(_rejection('daily', at));
      await store.close();
      store = await HiveTriggerRejectionStore.open(dir.path);

      final recent = await store.recent();

      expect(recent, hasLength(1));
      expect(recent.single.triggerId, 'daily');
      expect(recent.single.at, at);
    });

    test('a record without v is read as version 1', () async {
      final box = await Hive.openBox<String>('rejections');
      await box.put(
        'rej:legacy:1',
        jsonEncode({
          'triggerId': 'legacy',
          'chainId': 'chain-1',
          'depth': 0,
          'reason': 'disabled',
          'at': DateTime.utc(2026, 3, 10, 9).toIso8601String(),
        }),
      );

      final recent = await store.recent();

      expect(recent, hasLength(1));
      expect(recent.single.triggerId, 'legacy');
      expect(recent.single.reason, TriggerRejectionReason.disabled);
    });

    test('a corrupt or unreadable record is skipped, not fatal', () async {
      final box = await Hive.openBox<String>('rejections');
      final at = DateTime.utc(2026, 3, 10, 9);
      await box.put('rej:broken:1', '{');
      await box.put('rej:future:2', jsonEncode({'v': 2}));
      await box.put(
        'rej:badreason:4',
        jsonEncode({
          'v': 1,
          'triggerId': 'badreason',
          'chainId': 'chain-1',
          'depth': 0,
          'reason': 'not-a-reason',
          'at': at.toIso8601String(),
        }),
      );
      await box.put('rej:good:3', jsonEncode(_rejection('good', at).toJson()));

      final recent = await store.recent();

      expect(recent, hasLength(1));
      expect(recent.single.triggerId, 'good');
    });

    test('two rejections at the same instant are both kept', () async {
      final at = DateTime.utc(2026, 3, 10, 9);
      await store.append(_rejection('a', at, chainId: 'first'));
      await store.append(_rejection('a', at, chainId: 'second'));

      final kept = await store.forTrigger('a');

      expect(kept.map((r) => r.chainId), ['first', 'second']);
    });

    test(
      'the newest records per trigger are kept, older ones evicted',
      () async {
        final base = DateTime.utc(2026, 3, 10, 9);
        for (var i = 0; i < 205; i++) {
          await store.append(
            _rejection('a', base.add(Duration(seconds: i)), chainId: 'c$i'),
          );
        }

        final kept = await store.forTrigger('a', limit: 1000);

        expect(kept, hasLength(TriggerRejectionStorePort.retention));
        // The five oldest are gone; the first kept record is the sixth written.
        expect(kept.first.chainId, 'c5');
        expect(kept.last.chainId, 'c204');
      },
    );

    test('a trigger id that prefixes another does not read or evict its rejections', () async {
      final base = DateTime.utc(2026, 3, 10, 9);
      await store.append(_rejection('a:b', base, chainId: 'other'));
      for (var i = 0; i < 205; i++) {
        await store.append(
          _rejection('a', base.add(Duration(seconds: i)), chainId: 'a-$i'),
        );
      }

      final a = await store.forTrigger('a', limit: 1000);
      final other = await store.forTrigger('a:b', limit: 1000);

      expect(a, hasLength(TriggerRejectionStorePort.retention));
      expect(a.where((r) => r.triggerId == 'a:b'), isEmpty);
      expect(other, hasLength(1));
      expect(other.single.chainId, 'other');
    });

    test('two triggers keep independent histories', () async {
      final base = DateTime.utc(2026, 3, 10, 9);
      await store.append(_rejection('a', base, chainId: 'a-0'));
      await store.append(
        _rejection('a', base.add(const Duration(minutes: 1)), chainId: 'a-1'),
      );
      await store.append(_rejection('b', base, chainId: 'b-0'));

      expect((await store.forTrigger('a')).map((r) => r.chainId), [
        'a-0',
        'a-1',
      ]);
      expect((await store.forTrigger('b')).map((r) => r.chainId), ['b-0']);
      expect(await store.recent(), hasLength(3));
    });
  });
}

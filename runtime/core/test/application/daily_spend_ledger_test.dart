// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('DailySpendLedger', () {
    test('charges accumulate and the limit is reached exactly', () {
      final ledger = DailySpendLedger(limit: 100);

      expect(ledger.exceeded, isFalse);
      expect(ledger.remaining, 100);

      ledger
        ..charge(40)
        ..charge(60);

      expect(ledger.spentToday, 100);
      expect(ledger.exceeded, isTrue);
      expect(ledger.remaining, 0);
    });

    test('a null limit is unlimited', () {
      final ledger = DailySpendLedger(limit: null);

      ledger.charge(1_000_000);

      expect(ledger.exceeded, isFalse);
      expect(ledger.remaining, isNull);
      expect(ledger.spentToday, 1_000_000);
    });

    test('a new UTC day resets the counter', () {
      var now = DateTime.utc(2026, 11, 30, 23, 59);
      final ledger = DailySpendLedger(limit: 100, clock: () => now);

      ledger.charge(80);
      expect(ledger.spentToday, 80);
      expect(ledger.exceeded, isFalse);

      // Cross midnight: the next charge lands in a fresh day.
      now = DateTime.utc(2026, 12, 1, 0, 1);
      ledger.charge(50);

      expect(ledger.spentToday, 50);
      expect(ledger.exceeded, isFalse);
    });

    test('the limit can be exceeded by a single charge', () {
      final ledger = DailySpendLedger(limit: 100);

      ledger.charge(250);

      expect(ledger.spentToday, 250);
      expect(ledger.exceeded, isTrue);
      expect(ledger.remaining, -150);
    });
  });
}

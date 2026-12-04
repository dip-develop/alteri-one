// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The next-fire computation for `cron` and `interval` schedules
/// (docs/spec/domain.md, section 8.7; docs/plan/M9.md Step 3).
library;

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('nextCronFire', () {
    test('honours a */n step', () {
      final after = DateTime(2026, 3, 10, 10, 7);
      expect(
        nextCronFire('*/15 * * * *', after),
        DateTime(2026, 3, 10, 10, 15),
      );
    });

    test('honours an a-b range', () {
      final after = DateTime(2026, 3, 10, 8, 30);
      expect(nextCronFire('0 9-17 * * *', after), DateTime(2026, 3, 10, 9));
    });

    test('honours a comma list', () {
      final after = DateTime(2026, 3, 10, 10);
      expect(nextCronFire('0 9,12,18 * * *', after), DateTime(2026, 3, 10, 12));
    });

    test('honours a day-of-week field', () {
      // 2026-03-10 is a Tuesday; the next Monday 09:00 is 2026-03-16.
      final after = DateTime(2026, 3, 10, 10, 15);
      expect(nextCronFire('0 9 * * 1', after), DateTime(2026, 3, 16, 9));
    });

    test('throws a StateError when nothing matches within a year', () {
      // The 31st of February never exists.
      final after = DateTime(2026);
      expect(
        () => nextCronFire('0 0 31 2 *', after),
        throwsA(isA<StateError>()),
      );
    });

    test('computes the next fire across a DST spring-forward', () {
      // 2026-03-08 02:00 is the US spring-forward instant. A fixed UTC
      // reference keeps the wall-clock arithmetic deterministic on any host;
      // the function reads only the reference's fields and returns local time.
      final after = DateTime.utc(2026, 3, 8, 1, 30);
      expect(nextCronFire('0 2 * * *', after), DateTime(2026, 3, 8, 2));
    });
  });

  group('nextIntervalFire', () {
    test('adds the parsed interval to the reference', () {
      final after = DateTime(2026, 3, 10, 10, 15);
      expect(nextIntervalFire('15m', after), DateTime(2026, 3, 10, 10, 30));
    });
  });

  group('parseInterval', () {
    test('parses seconds, minutes, hours, and days', () {
      expect(parseInterval('30s'), const Duration(seconds: 30));
      expect(parseInterval('15m'), const Duration(minutes: 15));
      expect(parseInterval('2h'), const Duration(hours: 2));
      expect(parseInterval('1d'), const Duration(days: 1));
    });

    test('throws a FormatException on a malformed token', () {
      expect(() => parseInterval('bogus'), throwsA(isA<FormatException>()));
      expect(() => parseInterval('15x'), throwsA(isA<FormatException>()));
    });
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The next fire time of a trigger's `cron` or `interval` schedule
/// (docs/spec/domain.md, section 8.7; docs/spikes/m9-triggers-services.md).
///
/// Pure and deterministic: every function takes the reference time as an
/// argument, so a test injects a fixed clock. The cron subset is the five-field
/// form the loader accepts (`*`, `*/n`, `a`, `a-b`, and comma lists); the
/// interval token is a count and a unit (`15m`, `1h`, `30s`, `2d`).
library;

/// The next time strictly after [after] that matches the five-field cron
/// [expression], scanning minute by minute.
///
/// Throws a [FormatException] when [expression] is not five fields, and a
/// [StateError] when no match is found within a year (a bad expression fails
/// loudly instead of looping forever).
DateTime nextCronFire(String expression, DateTime after) {
  final fields = _CronFields.parse(expression);
  var candidate = DateTime(
    after.year,
    after.month,
    after.day,
    after.hour,
    after.minute,
  ).add(const Duration(minutes: 1));
  final limit = candidate.add(const Duration(days: 366));
  while (candidate.isBefore(limit)) {
    if (fields.matches(candidate)) return candidate;
    candidate = candidate.add(const Duration(minutes: 1));
  }
  throw StateError('no fire time within a year for $after');
}

/// The next time strictly after [after] for an interval [token] such as `15m`.
///
/// Throws a [FormatException] when [token] is not a count and a unit.
DateTime nextIntervalFire(String token, DateTime after) =>
    after.add(parseInterval(token));

/// Parses an interval [token] (`15m`, `1h`, `30s`, `2d`) into a [Duration].
///
/// Throws a [FormatException] when the token is malformed.
Duration parseInterval(String token) {
  final match = _intervalPattern.firstMatch(token.trim());
  if (match == null) {
    throw FormatException('invalid interval "$token"; expected like "15m"');
  }
  final count = int.parse(match.group(1)!);
  final unit = match.group(2)!;
  return switch (unit) {
    's' => Duration(seconds: count),
    'm' => Duration(minutes: count),
    'h' => Duration(hours: count),
    'd' => Duration(days: count),
    _ => throw FormatException('invalid interval unit "$unit"'),
  };
}

final RegExp _intervalPattern = RegExp(r'^(\d+)([smhd])$');

/// The five fields of a cron expression: minute, hour, day-of-month, month,
/// day-of-week.
final class _CronFields {
  new(this.minute, this.hour, this.dom, this.month, this.dow);

  final Set<int> minute;
  final Set<int> hour;
  final Set<int> dom;
  final Set<int> month;
  final Set<int> dow;

  /// Parses [expression] into field sets. Supports `*`, `*/n`, `a`, `a-b`, and
  /// comma lists.
  static _CronFields parse(String expression) {
    final parts = expression.trim().split(RegExp(r'\s+'));
    if (parts.length != 5) {
      throw FormatException('expected 5 cron fields, got ${parts.length}');
    }
    return _CronFields(
      _field(parts[0], 0, 59),
      _field(parts[1], 0, 23),
      _field(parts[2], 1, 31),
      _field(parts[3], 1, 12),
      _field(parts[4], 0, 6),
    );
  }

  static Set<int> _field(String spec, int min, int max) {
    final result = <int>{};
    for (final token in spec.split(',')) {
      final stepSplit = token.split('/');
      final range = stepSplit[0];
      final step = stepSplit.length > 1 ? int.parse(stepSplit[1]) : 1;
      int lo;
      int hi;
      if (range == '*') {
        lo = min;
        hi = max;
      } else if (range.contains('-')) {
        final bounds = range.split('-');
        lo = int.parse(bounds[0]);
        hi = int.parse(bounds[1]);
      } else {
        lo = int.parse(range);
        hi = stepSplit.length > 1 ? max : lo;
      }
      for (var value = lo; value <= hi; value += step) {
        result.add(value);
      }
    }
    return result;
  }

  /// Whether [when] matches every field. Day-of-week uses the standard cron
  /// rule: when both day fields are restricted, a match on either is enough.
  bool matches(DateTime when) {
    if (!minute.contains(when.minute)) return false;
    if (!hour.contains(when.hour)) return false;
    if (!month.contains(when.month)) return false;
    final domMatch = dom.contains(when.day);
    final dowMatch = dow.contains(when.weekday % 7);
    final domRestricted = dom.length != 31;
    final dowRestricted = dow.length != 7;
    if (domRestricted && dowRestricted) return domMatch || dowMatch;
    return domMatch && dowMatch;
  }
}

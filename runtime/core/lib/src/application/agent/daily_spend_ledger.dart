// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The global daily token spending limit shared by every run of the daemon
/// (docs/spec/task-mode.md, section 29.5; docs/spec/prompts-config.md,
/// section 14).
///
/// One instance lives for the daemon's lifetime. Each run charges the tokens
/// its model turns consume through [charge]; a run that would cross the limit
/// stops at `budgetExceeded`. The counter resets when the UTC day changes, so a
/// new day starts with a fresh allowance. A `null` [limit] means unlimited, the
/// fail-closed default before the daemon installs the configured limit.
final class DailySpendLedger {
  /// Creates the ledger over [limit] tokens per day, or unlimited when [limit]
  /// is `null`.
  ///
  /// [clock] is the wall clock, injectable so a test can cross a day boundary
  /// without waiting; it defaults to the UTC system clock.
  new({required this.limit, DateTime Function()? clock})
    : _clock = clock ?? _utcNow;

  /// The configured daily token limit, or `null` when unlimited.
  final int? limit;

  int _spent = 0;
  DateTime? _day;
  final DateTime Function() _clock;

  static DateTime _utcNow() => DateTime.now().toUtc();

  static DateTime _dayOf(DateTime at) =>
      DateTime.utc(at.year, at.month, at.day);

  /// The tokens charged so far today.
  int get spentToday => _spent;

  /// Whether today's spending has reached or passed the limit.
  bool get exceeded => limit != null && _spent >= limit!;

  /// The tokens still available today, or `null` when unlimited.
  int? get remaining => limit == null ? null : limit! - _spent;

  /// Charges [tokens] against today's budget, rolling over to a fresh day
  /// first when the clock has moved to a new UTC day.
  void charge(int tokens) {
    final day = _dayOf(_clock());
    if (_day != null && day != _day) _spent = 0;
    _day = day;
    _spent += tokens;
  }
}

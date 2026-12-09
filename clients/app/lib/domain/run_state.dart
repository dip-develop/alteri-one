// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Run-state names as `GET /v1/runs` reports them (docs/spec/api.md, 16.3).
abstract final class RunState {
  static const String queued = 'queued';
  static const String running = 'running';
  static const String waitingApproval = 'waitingApproval';
  static const String paused = 'paused';
  static const String completed = 'completed';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';
  static const String budgetExceeded = 'budgetExceeded';
  static const String interrupted = 'interrupted';

  /// Every state the list filter offers.
  static const List<String> all = <String>[
    queued,
    running,
    waitingApproval,
    paused,
    completed,
    failed,
    cancelled,
    budgetExceeded,
    interrupted,
  ];
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The outcome of one `GET /v1/doctor` check.
enum DoctorCheckStatus {
  /// The check passed.
  ok,

  /// The check found a deviation that does not block the daemon.
  warn,

  /// The check failed.
  fail,

  /// The check did not run, for example because its input is unavailable.
  skipped,

  /// A status this client does not know; [DoctorCheck.statusName] keeps the
  /// raw name so it is still shown.
  unknown,
}

/// One doctor check row.
final class DoctorCheck {
  const new({
    required this.name,
    required this.status,
    required this.statusName,
    required this.detail,
  });

  /// The check identifier, for example `daemon` or `llama_tools`.
  final String name;

  /// The decoded outcome.
  final DoctorCheckStatus status;

  /// The raw outcome name from the wire, used as the display label.
  final String statusName;

  /// A secret-free explanation.
  final String detail;

  /// Whether the pane renders this row as an error.
  bool get failed => status == DoctorCheckStatus.fail;
}

/// The doctor report: the ordered checks and the scopes the token grants.
final class DoctorReport {
  const new({required this.checks, required this.scopes});

  /// The checks, in the order the daemon renders them.
  final List<DoctorCheck> checks;

  /// The wire names of the scopes the caller's token grants.
  final List<String> scopes;
}

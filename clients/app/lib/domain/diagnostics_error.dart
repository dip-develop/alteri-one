// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'read_only_notice.dart';

/// A diagnostics request the daemon rejected, translated from the wire client
/// at the repository boundary so presentation code does not import
/// `alteri_one_client` exception types.
sealed class DiagnosticsError implements Exception {
  const new(this.message);

  /// A secret-free explanation safe to show in the shell.
  final String message;
}

/// The token lacks the `read` scope `GET /v1/doctor` needs (HTTP 401 or 403).
final class DiagnosticsReadOnlyError extends DiagnosticsError {
  const new([super.message = readOnlyNotice]);
}

/// The daemon could not produce the doctor report.
final class DiagnosticsFailure extends DiagnosticsError {
  const new(super.message);
}

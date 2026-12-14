// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'read_only_notice.dart';

/// A trigger request the daemon rejected, translated from the wire client at
/// the repository boundary so presentation code does not import
/// `alteri_one_client` exception types.
sealed class TriggerError implements Exception {
  const new(this.message);

  /// A secret-free explanation safe to show in the shell.
  final String message;
}

/// The token lacks the scope the trigger request needs (HTTP 401 or 403);
/// the pane stays read-only instead of showing an error dialog. The message
/// names the missing scope: the generic notice for the list (`read`), the
/// admin notice for a toggle.
final class TriggerReadOnlyError extends TriggerError {
  const new([super.message = readOnlyNotice]);
}

/// The daemon could not complete the trigger request.
final class TriggerFailure extends TriggerError {
  const new(super.message);
}

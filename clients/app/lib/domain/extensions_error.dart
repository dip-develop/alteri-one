// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'read_only_notice.dart';

/// An extension request the daemon rejected, translated from the wire client
/// at the repository boundary so presentation code does not import
/// `alteri_one_client` exception types.
sealed class ExtensionsError implements Exception {
  const new(this.message);

  /// A secret-free explanation safe to show in the shell.
  final String message;
}

/// The token lacks the scope `GET /v1/extensions` needs (HTTP 401 or 403).
final class ExtensionsReadOnlyError extends ExtensionsError {
  const new([super.message = readOnlyNotice]);
}

/// The daemon could not complete the extension request.
final class ExtensionsFailure extends ExtensionsError {
  const new(super.message);
}

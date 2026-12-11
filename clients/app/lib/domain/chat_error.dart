// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A chat request the daemon rejected, translated from the wire client at the
/// repository boundary so presentation code does not import
/// `alteri_one_client` exception types.
sealed class ChatError implements Exception {
  const new(this.message);

  /// A secret-free explanation safe to show in the shell.
  final String message;
}

/// The token was rejected or lacks the `read.io` scope (HTTP 401 or 403).
final class ChatUnauthorizedError extends ChatError {
  const new([super.message = 'unauthorized: the token was rejected']);
}

/// The daemon could not complete the chat request.
final class ChatFailure extends ChatError {
  const new(super.message);
}

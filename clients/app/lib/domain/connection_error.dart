// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A connection failure translated from the wire client, so presentation code
/// does not depend on `alteri_one_client` exception types.
sealed class ConnectionError implements Exception {
  /// Creates an error with a human-readable [message].
  const new(this.message);

  /// A secret-free explanation safe to show in the shell.
  final String message;
}

/// The daemon rejected the bearer token (HTTP 401 or 403).
final class UnauthorizedError extends ConnectionError {
  /// Creates the error with the default token hint.
  const new([super.message = 'the daemon rejected the token']);
}

/// The daemon speaks a different protocol major version.
final class VersionMismatchError extends ConnectionError {
  /// Creates the error for [serverMajor] against the supported version.
  const new(this.serverMajor, this.supported)
    : super(
        'the daemon speaks protocol $serverMajor; '
        'this client supports $supported',
      );

  /// The major version the daemon reported, or `null` when absent.
  final int? serverMajor;

  /// The major version this client supports.
  final int supported;
}

/// The daemon could not be reached or returned an unexpected error.
final class ConnectionFailure extends ConnectionError {
  /// Creates the error with [message].
  const new(super.message);
}

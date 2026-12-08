// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A rejected run lifecycle action, translated from the wire client at the
/// repository boundary so presentation code does not import
/// `alteri_one_client` exception types.
sealed class RunActionError implements Exception {
  /// Creates an error with a human-readable [message].
  const new(this.message);

  /// A secret-free explanation safe to show in the shell.
  final String message;
}

/// The run is in a state that does not allow the action (HTTP 409).
final class RunNotAllowedError extends RunActionError {
  /// Creates the error.
  const new([super.message = 'not allowed in this state']);
}

/// The run or checkpoint is unknown (HTTP 404).
final class RunNotFoundError extends RunActionError {
  /// Creates the error.
  const new([super.message = 'the run or checkpoint was not found']);
}

/// The daemon could not perform the action for another reason.
final class RunActionFailure extends RunActionError {
  /// Creates the error with [message].
  const new(super.message);
}

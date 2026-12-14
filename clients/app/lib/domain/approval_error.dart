// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'read_only_notice.dart';

/// An approval request the daemon rejected, translated from the wire client
/// at the repository boundary so presentation code does not import
/// `alteri_one_client` exception types.
sealed class ApprovalError implements Exception {
  const new(this.message);

  /// A secret-free explanation safe to show in the shell.
  final String message;
}

/// The token lacks the scope the approval request needs (HTTP 401 or 403);
/// the pane stays read-only instead of showing an error dialog. The message
/// names the missing scope: the generic notice for the list, the approve
/// notice for a decision.
final class ApprovalReadOnlyError extends ApprovalError {
  const new([super.message = readOnlyNotice]);
}

/// The approval is unknown (HTTP 404).
final class ApprovalNotFoundError extends ApprovalError {
  const new([super.message = 'the approval was not found']);
}

/// The approval was already decided (HTTP 409).
final class ApprovalAlreadyDecidedError extends ApprovalError {
  const new([super.message = 'the approval was already decided']);
}

/// The daemon could not complete the approval request.
final class ApprovalFailure extends ApprovalError {
  const new(super.message);
}

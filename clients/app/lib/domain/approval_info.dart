// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A tool call waiting for the owner's decision, mapped from the REST
/// `ApprovalRequestView` in the data layer so presentation code never
/// imports `alteri_one_client`.
final class ApprovalInfo {
  const new({
    required this.id,
    required this.runId,
    required this.tool,
    this.input,
    required this.deadline,
  });

  /// The approval identifier.
  final String id;

  /// The run that requested the approval.
  final String runId;

  /// The LLM name of the tool that wants to run.
  final String tool;

  /// The decoded JSON tool arguments, or `null` when the daemon withheld
  /// them (the caller's token lacks `read.io`) or the field is absent.
  final Object? input;

  /// When the approval expires.
  final DateTime deadline;
}

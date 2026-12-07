// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Client-facing events, mapped once from the daemon's `AgentEvent` wire
/// types in the data layer so screens never see the protocol
/// (docs/spec/clients-cli.md, section 20).
sealed class AppEvent {
  /// Creates an event that happened at [at].
  const new({required this.at});

  /// When the event happened, as the daemon reported it.
  final DateTime at;
}

/// A run left the queue and started executing.
final class RunStartedEvent extends AppEvent {
  /// Creates the event for [runId] on [profile].
  const new({required super.at, required this.runId, required this.profile});

  /// The run identifier.
  final String runId;

  /// The profile the run executes.
  final String profile;
}

/// A run reached a terminal state.
final class RunFinishedEvent extends AppEvent {
  /// Creates the event for [runId], terminated in [state].
  const new({
    required super.at,
    required this.runId,
    required this.state,
    this.result,
  });

  /// The run identifier.
  final String runId;

  /// The terminal state name, for example `completed` or `failed`.
  final String state;

  /// The final reply text when the run completed, else `null`.
  final String? result;
}

/// A tool call is waiting for the owner's decision.
final class ApprovalRequestedEvent extends AppEvent {
  /// Creates the event for approval [approvalId] in [runId].
  const new({
    required super.at,
    required this.approvalId,
    required this.runId,
    required this.tool,
  });

  /// The approval identifier.
  final String approvalId;

  /// The run that requested the approval.
  final String runId;

  /// The LLM name of the tool that wants to run.
  final String tool;
}

/// An approval was granted or denied.
final class ApprovalResolvedEvent extends AppEvent {
  /// Creates the event for approval [approvalId].
  const new({
    required super.at,
    required this.approvalId,
    required this.granted,
  });

  /// The approval identifier.
  final String approvalId;

  /// Whether the action may run.
  final bool granted;
}

/// The daemon is shutting down.
final class ServerShutdownEvent extends AppEvent {
  /// Creates the event.
  const new({required super.at});
}

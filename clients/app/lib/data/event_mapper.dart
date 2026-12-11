// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../domain/app_event.dart';

/// Maps daemon `AgentEvent` wire types to [AppEvent]s in one place and tracks
/// the last journal sequence seen.
///
/// The connection layer owns this instance, so every screen receives the same
/// client-facing events and the same `since` value on resubscribe
/// (docs/spec/clients-cli.md, section 20). [UnknownEvent] and known types the
/// shell does not render are skipped; they still advance [lastSeq].
final class AgentEventMapper {
  int _lastSeq = 0;

  /// The highest journal sequence seen so far, sent as `since` on resubscribe.
  int get lastSeq => _lastSeq;

  /// Maps [event] to an [AppEvent], or returns `null` when it is not rendered.
  AppEvent? map(AgentEvent event) {
    final int? seq = event.seq;
    if (seq != null && seq > _lastSeq) _lastSeq = seq;
    return switch (event) {
      RunStarted(:final runId, :final profile) => RunStartedEvent(
        at: event.at,
        runId: runId,
        profile: profile,
      ),
      RunFinished(:final runId, :final state, :final result) =>
        RunFinishedEvent(
          at: event.at,
          runId: runId,
          state: state,
          result: result,
        ),
      ApprovalRequested(:final approvalId, :final runId, :final tool) =>
        ApprovalRequestedEvent(
          at: event.at,
          approvalId: approvalId,
          runId: runId,
          tool: tool,
        ),
      ApprovalResolved(:final approvalId, :final granted) =>
        ApprovalResolvedEvent(
          at: event.at,
          approvalId: approvalId,
          granted: granted,
        ),
      ServerShutdown() => ServerShutdownEvent(at: event.at),
      // `run.delta` is ephemeral and the daemon does not publish it today; the
      // transcript snapshot is the conversation, so it maps to nothing.
      RunDelta() => null,
      _ => null,
    };
  }
}

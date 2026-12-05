// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../../domain/run.dart';
import '../agent/approval_service.dart';
import 'approval_channel.dart';
import 'approval_outcome.dart';

/// How long the owner has to answer a chat or resident approval
/// (docs/spec/domain.md, section 8.8).
///
/// One place for the duration, so the record the bridge writes and the
/// deadline the channel enforces cannot drift apart.
const Duration defaultApprovalTimeout = Duration(seconds: 60);

/// How long the owner has to answer an approval of a task run
/// (docs/spec/domain.md, section 8.8).
///
/// Longer than [defaultApprovalTimeout] because a task is resumable: on
/// timeout it pauses instead of refusing the step outright.
const Duration taskApprovalTimeout = Duration(hours: 24);

/// The approval timeout for [mode] (docs/spec/domain.md, section 8.8).
///
/// A task run waits a day; chat and resident runs use
/// [defaultApprovalTimeout].
Duration approvalTimeoutFor(RunMode mode) =>
    mode == RunMode.task ? taskApprovalTimeout : defaultApprovalTimeout;

/// An [ApprovalService] that asks the owner through an [ApprovalChannel]
/// (docs/spec/domain.md, sections 8.8 and 9).
///
/// It decides nothing: the policy gate already returned `ask`, and this
/// service only turns the channel's answer into the [ApprovalOutcome] the loop
/// and the journal need. [decide] is the whole policy of the service and the
/// only method with a reason: no answer before the per-mode timeout is
/// [ApprovalOutcome.timeout], a channel that throws or is closed is
/// [ApprovalOutcome.channelError], and both are refusals. [ask] is the
/// [ApprovalService] contract and delegates to [decide], so a caller that only
/// knows the interface still sees a refusal.
final class ChannelApprovalService implements ReasonedApprovalService {
  /// Creates the service that asks through [channel].
  ///
  /// [timeout] overrides the per-mode deadline for tests; when it is `null`
  /// [approvalTimeoutFor] selects one from the run mode. [clock] is injectable
  /// for tests; it stamps [ApprovalPrompt.deadline].
  new({
    required ApprovalChannel channel,
    this.timeout,
    DateTime Function()? clock,
    // ignore: prefer_initializing_formals
  }) : _channel = channel,
       _clock = clock ?? _utcNow;

  /// The channel that shows the prompt to the owner.
  final ApprovalChannel _channel;

  /// Overrides the per-mode timeout; `null` selects it by run mode.
  final Duration? timeout;

  /// The clock that stamps the deadline.
  final DateTime Function() _clock;

  /// The deadline [decide] applies and records for [mode].
  Duration timeoutFor(RunMode mode) => timeout ?? approvalTimeoutFor(mode);

  static DateTime _utcNow() => DateTime.now().toUtc();

  @override
  Future<bool> ask(Run run, ToolSpec tool, Map<String, Object?> input) async {
    final outcome = await decide(run, tool, input);
    return outcome == ApprovalOutcome.granted;
  }

  @override
  Future<ApprovalOutcome> decide(
    Run run,
    ToolSpec tool,
    Map<String, Object?> input,
  ) async {
    final Duration window = timeoutFor(run.mode);
    final ApprovalPrompt prompt = ApprovalPrompt(
      run.id,
      tool.llmName,
      input,
      _clock().add(window),
    );
    try {
      // `timeout` abandons the channel's future: a channel that never answers
      // (a blocking stdin read) cannot be cancelled, so the abandoned future
      // keeps running and its eventual answer is dropped.
      final bool granted = await _channel.askApproval(prompt).timeout(window);
      return granted ? ApprovalOutcome.granted : ApprovalOutcome.refused;
    } on TimeoutException {
      // No answer before the deadline is a refusal with its own reason
      // (section 8.8); the bridge journals it as `timeout`.
      return ApprovalOutcome.timeout;
    } on Exception catch (_) {
      // A closed channel, an EOF, a broken transport: refuse, do not fail the
      // run. The bridge journals the cause as `channel_error`.
      return ApprovalOutcome.channelError;
    }
  }
}

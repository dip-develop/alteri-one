// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import '../../domain/ids.dart';
import 'approval_channel.dart';
import 'approval_decision_sink.dart';

/// The daemon's default interactive [ApprovalChannel]: it answers each prompt
/// from the owner's `POST /v1/approvals/{id}` decision
/// (docs/adr/0045-api-approval-transport.md).
///
/// The [ApprovalDecisionSink] is the single authority: the run bridge registers
/// one future per ask and publishes it on [ApprovalDecisionSink.registrations],
/// and this channel observes that stream. It never calls `register` itself, so
/// an ask has exactly one completer and a decision cannot be lost between two
/// of them.
///
/// A prompt is matched by exact [ApprovalPrompt.runId] equality, never by a
/// string prefix: run ids can contain `:`, and a decision for run A must not
/// answer run B. A prompt with no registration (and any prompt after the sink
/// closed) refuses immediately.
final class ApiApprovalChannel implements ApprovalChannel {
  /// Subscribes to [sink] once for the channel's lifetime.
  ///
  /// A `listen` rather than `firstWhere`: a lookup on a closed broadcast stream
  /// throws a `StateError`, which is an [Error] and would escape
  /// `ChannelApprovalService.decide` (it catches only [Exception]). A `listen`
  /// ends quietly when the stream closes.
  new(this._sink) {
    _subscription = _sink.registrations.listen(
      (registration) => _pending[registration.runId] = registration.decision,
      onDone: () => _closed = true,
    );
  }

  final ApprovalDecisionSink _sink;

  /// The decision future of each run that has a pending registration.
  final Map<RunId, Future<bool>> _pending = {};

  StreamSubscription<ApprovalRegistration>? _subscription;
  bool _closed = false;

  @override
  Future<bool> askApproval(ApprovalPrompt prompt) {
    if (_closed) return Future<bool>.value(false);
    return _pending.remove(prompt.runId) ?? Future<bool>.value(false);
  }

  /// Stops observing the sink; a later ask refuses.
  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    _pending.clear();
    await _subscription?.cancel();
    _subscription = null;
  }
}

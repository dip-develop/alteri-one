// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import '../../domain/ids.dart';

/// The result of a decision delivered through [ApprovalDecisionSink].
enum ApprovalDecisionSinkOutcome {
  /// The decision was delivered to the waiting ask.
  applied,

  /// A decision was already recorded for the id; the first answer wins.
  alreadyDecided,

  /// The id was never a pending approval.
  unknown,
}

/// The shared delivery point for an owner's approval decision
/// (docs/spec/api.md, section 16.3; docs/plan/M9.md Step 7).
///
/// A run blocked in `waitingApproval` waits on two things: the interactive
/// [ApprovalChannel](approval_channel.dart) the inner service prompts, and the
/// future handed out by [register]. The HTTP `POST /v1/approvals/{id}` route
/// delivers the owner's answer through [decide], which completes that future,
/// so a run resumes without the interactive channel. The first answer wins: a
/// second [decide] for the same id is [ApprovalDecisionSinkOutcome.alreadyDecided],
/// and the route maps it to a `409`.
///
/// The sink is the authority for whether an approval is still pending; the
/// `ApprovalsBloc` stays the read projection the `GET /v1/approvals` route
/// lists. The bridge keeps the two in step: it [register]s when it asks and
/// [abandon]s when the inner channel resolved the request first.
final class ApprovalDecisionSink {
  final Map<ApprovalId, Completer<bool>> _pending = {};
  final Set<ApprovalId> _decided = {};

  /// Registers [id] as pending and returns the future the owner's decision
  /// completes.
  ///
  /// The caller must [abandon] the id if it resolves the request another way,
  /// so a later [decide] is a conflict rather than a delivery to a stale ask.
  Future<bool> register(ApprovalId id) {
    final completer = Completer<bool>();
    _pending[id] = completer;
    return completer.future;
  }

  /// Records the owner's [approved] decision for [id].
  ApprovalDecisionSinkOutcome decide(ApprovalId id, bool approved) {
    if (_decided.contains(id)) {
      return ApprovalDecisionSinkOutcome.alreadyDecided;
    }
    final completer = _pending.remove(id);
    if (completer == null) {
      return ApprovalDecisionSinkOutcome.unknown;
    }
    _decided.add(id);
    completer.complete(approved);
    return ApprovalDecisionSinkOutcome.applied;
  }

  /// Marks [id] resolved without a decision through the sink, because the inner
  /// channel answered first or the request was abandoned. A later [decide] is
  /// then a conflict, never a delivery to a resolved approval.
  void abandon(ApprovalId id) {
    _pending.remove(id);
    _decided.add(id);
  }

  /// Whether [id] is still waiting for a decision through the sink.
  bool isPending(ApprovalId id) => _pending.containsKey(id);
}

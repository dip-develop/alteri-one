// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import '../../domain/ids.dart';
import 'channel_approval_service.dart';

/// The result of a decision delivered through [ApprovalDecisionSink].
enum ApprovalDecisionSinkOutcome {
  /// The decision was delivered to the waiting ask.
  applied,

  /// A decision was already recorded for the id; the first answer wins.
  alreadyDecided,

  /// The id was never a pending approval.
  unknown,
}

/// One pending ask as [ApprovalDecisionSink.register] publishes it.
///
/// It carries the run so a channel can match its own prompt, and the future
/// the sink completes when the owner answers.
final class ApprovalRegistration {
  /// Creates a registration.
  const new(this.id, this.runId, this.decision);

  /// The approval id the decision is addressed to.
  final ApprovalId id;

  /// The run that waits for the decision.
  final RunId runId;

  /// Completes with the owner's answer, or `false` when the ask is abandoned
  /// or the sink closes.
  final Future<bool> decision;
}

/// The shared delivery point for an owner's approval decision
/// (docs/spec/api.md, section 16.3; docs/adr/0045-api-approval-transport.md).
///
/// A run blocked in `waitingApproval` waits on two things: the interactive
/// [ApprovalChannel](approval_channel.dart) the inner service prompts, and the
/// future handed out by [register]. The HTTP `POST /v1/approvals/{id}` route
/// delivers the owner's answer through [decide], which completes that future,
/// so a run resumes without the interactive channel. The first answer wins: a
/// second [decide] for the same id is [ApprovalDecisionSinkOutcome.alreadyDecided],
/// and the route maps it to a `409`.
///
/// Every registration is also published on [registrations] so the default
/// `ApiApprovalChannel` can observe the run-scoped asks and hand the same
/// future to the inner service. The channel never registers a second future:
/// that would give one ask two completers and a deadlock when only one is
/// answered.
///
/// The sink is the authority for whether an approval is still pending; the
/// `ApprovalsBloc` stays the read projection the `GET /v1/approvals` route
/// lists. The bridge keeps the two in step: it [register]s when it asks and
/// [abandon]s when the inner channel resolved the request first.
///
/// The sink is a daemon-lifetime singleton, so the set of decided ids is
/// bounded: an id is remembered only for [resolutionWindow] (the task approval
/// timeout by default, so a duplicate decision stays a conflict for as long as
/// a task approval can be pending). An id decided within the window is a
/// conflict; once it ages out it is treated as
/// [ApprovalDecisionSinkOutcome.unknown]. Expired entries are pruned on every
/// [decide] and [abandon].
final class ApprovalDecisionSink {
  /// Creates the sink.
  ///
  /// [resolutionWindow] bounds how long a decided id is remembered;
  /// [clock] is injectable for tests.
  new({
    this.resolutionWindow = taskApprovalTimeout,
    DateTime Function()? clock,
    // ignore: prefer_initializing_formals
  }) : _clock = clock ?? _utcNow;

  final Map<ApprovalId, Completer<bool>> _pending = {};
  final Map<ApprovalId, DateTime> _decided = {};
  final StreamController<ApprovalRegistration> _registrations =
      StreamController<ApprovalRegistration>.broadcast(sync: true);
  bool _closed = false;

  /// How long a decided id is remembered before it is pruned.
  final Duration resolutionWindow;

  final DateTime Function() _clock;

  /// The pending asks, in the order they were registered.
  ///
  /// Broadcast and synchronous: an `ask` may follow [register] in the same
  /// microtask, so an asynchronous event would lose the registration.
  Stream<ApprovalRegistration> get registrations => _registrations.stream;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Registers [id] as pending for [runId] and returns the future the owner's
  /// decision completes.
  ///
  /// The caller must [abandon] the id if it resolves the request another way,
  /// so a later [decide] is a conflict rather than a delivery to a stale ask.
  /// A stale [_decided] entry for the same id is cleared first: a resumed run
  /// that reuses an id must get a new decision, not the window's
  /// [ApprovalDecisionSinkOutcome.alreadyDecided].
  ///
  /// After [close] no ask can be awaited any more, so the returned future is
  /// already `false` and nothing is published.
  Future<bool> register(ApprovalId id, {required RunId runId}) {
    if (_closed) return Future<bool>.value(false);
    _decided.remove(id);
    final completer = Completer<bool>();
    _pending[id] = completer;
    // After storing the completer, so a listener that answers immediately
    // completes the future this call returns.
    _registrations.add(ApprovalRegistration(id, runId, completer.future));
    return completer.future;
  }

  /// Records the owner's [approved] decision for [id].
  ApprovalDecisionSinkOutcome decide(ApprovalId id, bool approved) {
    final now = _clock();
    _prune(now);
    if (_decided.containsKey(id)) {
      return ApprovalDecisionSinkOutcome.alreadyDecided;
    }
    final completer = _pending.remove(id);
    if (completer == null) {
      return ApprovalDecisionSinkOutcome.unknown;
    }
    _decided[id] = now;
    completer.complete(approved);
    return ApprovalDecisionSinkOutcome.applied;
  }

  /// Marks [id] resolved without a decision through the sink, because the inner
  /// channel answered first or the request was abandoned. The pending future
  /// completes `false`, so an ask that still waits cannot hang; a later
  /// [decide] is then a conflict, never a delivery to a resolved approval.
  void abandon(ApprovalId id) {
    final now = _clock();
    _prune(now);
    final completer = _pending.remove(id);
    _decided[id] = now;
    if (completer != null && !completer.isCompleted) completer.complete(false);
  }

  /// Completes every pending ask with `false`, stops publishing, and closes
  /// [registrations].
  ///
  /// `Daemon.stop` calls this so an in-flight ask is denied rather than left
  /// waiting for a decision that can no longer arrive.
  void close() {
    if (_closed) return;
    _closed = true;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pending.clear();
    unawaited(_registrations.close());
  }

  void _prune(DateTime now) {
    final cutoff = now.subtract(resolutionWindow);
    _decided.removeWhere((_, at) => !at.isAfter(cutoff));
  }
}

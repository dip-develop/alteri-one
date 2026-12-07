// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../approval_record.dart';
import '../checkpoint.dart';
import '../compaction.dart';
import '../host_effect.dart';
import '../ids.dart';
import '../invocation.dart';
import '../lifecycle_record.dart';
import '../messages.dart';
import '../model_call.dart';
import '../policy.dart';
import '../transcript.dart';

/// Port of the run journal (docs/spec/domain.md, section 8.5).
///
/// The journal is written before any side effect; run state is a projection
/// of the journal. Records are flushed to disk before the methods return.
abstract interface class JournalPort {
  /// Records the start of a run and returns its `seq`. The record is
  /// flushed to disk before this returns.
  Future<int> runStarted(RunId runId, String profile);

  /// Records the terminal state of a run and returns its `seq`. The record
  /// is flushed to disk before this returns.
  Future<int> runFinished(RunId runId, String state, String? result);

  /// Records the start of a tool call and returns its `seq`. The record is
  /// flushed to disk before this returns.
  Future<int> started(RunId runId, String tool, Risk risk);

  /// Records the start of a model call and returns its `seq`. The record is
  /// flushed to disk before this returns.
  Future<int> modelStarted(RunId runId);

  /// Records that the policy denied a call before it started.
  Future<void> denied(RunId runId, String tool, Risk risk, String reason);

  /// Records that the host refused an extension host-call before it reached
  /// the effect (docs/spec/extensions.md, section 11.4).
  ///
  /// [extensionId] is the calling extension, [operation] the host API
  /// operation (for example `secret` or `netGet`), and [permission] the
  /// permission that was required and missing. The record is flushed before
  /// this returns.
  Future<void> hostCallDenied(
    String extensionId,
    String operation,
    String permission,
  );

  /// Records the outcome of a started record, whether a tool invocation or a
  /// model call.
  Future<void> finished(
    RunId runId,
    int seq,
    InvocationStatus status,
    String? error,
  );

  /// Returns all tool invocations of a run, in `seq` order.
  Future<List<Invocation>> forRun(RunId runId);

  /// Returns all model calls of a run, in `seq` order.
  Future<List<ModelCall>> modelCallsForRun(RunId runId);

  /// Returns the run-lifecycle records with `seq` greater than [seq], in
  /// `seq` order, across all runs.
  Future<List<LifecycleRecord>> lifecycleAfter(int seq);

  /// Writes an approval request and flushes it before the owner is prompted.
  ///
  /// [deadline] is the instant after which no answer counts as a refusal
  /// (docs/spec/domain.md, section 8.8). Returns the `seq` of the lifecycle
  /// record written alongside the approval record.
  Future<int> approvalRequested(
    RunId runId,
    ApprovalId id,
    String tool,
    DateTime deadline,
  );

  /// Records the decision of an approval, or `null` when no request exists.
  ///
  /// [reason] is `granted`, `refused`, `timeout`, `cancelled`, or
  /// `channel_error` (docs/spec/open-questions.md Q12). Returns the `seq` of
  /// the lifecycle record written alongside the resolution.
  Future<int> approvalResolved(
    ApprovalId id, {
    required bool granted,
    required String reason,
    DateTime? at,
  });

  /// Returns the approval record of [id], or `null` when it is unknown.
  Future<ApprovalRecord?> approvalById(ApprovalId id);

  /// Returns all approval records of a run, oldest request first.
  Future<List<ApprovalRecord>> approvalsForRun(RunId runId);

  /// Appends [message] to the transcript of [runId] and returns its `seq`
  /// (docs/spec/storage.md, section 15.6; ADR-0029).
  ///
  /// The transcript is a projection for resume and compaction, not a gate.
  /// [taints] are the labels active at this point; the store copies them.
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  });

  /// Returns the transcript of [runId], in `seq` order.
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId);

  /// Writes a compaction summary and flushes it before the next model record
  /// is written (docs/spec/storage.md, section 15.7; ADR-0031).
  ///
  /// [fromSeq] and [toSeq] are the summarized transcript range; [taints] is
  /// the union of the range's untrusted labels. Returns the record's `seq`.
  Future<int> appendCompaction({
    required RunId runId,
    required int fromSeq,
    required int toSeq,
    required String summary,
    required Set<UntrustedSource> taints,
  });

  /// Returns the compaction records of [runId], in `seq` order.
  Future<List<CompactionRecord>> compactionsForRun(RunId runId);

  /// Writes [checkpoint] and flushes it before returning (section 15.6).
  Future<void> putCheckpoint(Checkpoint checkpoint);

  /// Returns the checkpoints of [runId], oldest first.
  Future<List<Checkpoint>> checkpointsForRun(RunId runId);

  /// Returns the checkpoint [cpId] of [runId], or `null` when it is unknown.
  Future<Checkpoint?> checkpointById(RunId runId, String cpId);

  /// Appends a host-effect record for [runId] and flushes it before returning
  /// (invariant 5: the journal is written before any side effect).
  ///
  /// Returns the record's `seq`. [beforeHash] is the hash of the affected file
  /// captured before a mutation; [afterHash] is `null` until the effect
  /// completes.
  Future<int> appendHostEffect(
    RunId runId,
    HostEffectOp op,
    String path,
    Risk risk, {
    String? beforeHash,
    String? afterHash,
  });

  /// Returns the host-effect records of [runId], in `seq` order.
  Future<List<HostEffectRecord>> hostEffectsForRun(RunId runId);
}

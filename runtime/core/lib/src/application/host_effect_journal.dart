// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../domain/host_effect.dart';
import '../domain/ids.dart';
import '../domain/ports/journal_port.dart';
import 'agent/checkpoint_recorder.dart';

/// Journals a mutating host operation before the host performs it
/// (invariant 5: the journal is written before any side effect).
///
/// The [HostApi] mutating operations call [record] and await it before the
/// effect. For a write-class operation ([HostEffectOp.needsCheckpoint]) the
/// checkpoint recorder runs first, so a checkpoint exists before the file
/// changes (docs/spec/task-mode.md, section 29.2). If either the checkpoint or
/// the journal write fails, the error propagates and the caller never reaches
/// the effect: the operation is fail-closed.
///
/// The model cannot start a rollback; only the owner restores a checkpoint.
final class HostEffectJournal {
  /// Creates the seam over [journal] for [runId].
  ///
  /// [checkpoints] is the checkpoint recorder triggered before a write-class
  /// effect; when it is `null` no checkpoint is taken (a run without the task
  /// checkpoint seam).
  new(this._journal, this._runId, {this.checkpoints});

  /// The journal the record is written to.
  final JournalPort _journal;

  /// The run the effect belongs to.
  final RunId _runId;

  /// The checkpoint recorder, or `null` when the run has none.
  final CheckpointRecorder? checkpoints;

  /// Journals [op] on [path] with [risk] before the effect runs.
  ///
  /// A checkpoint is captured first when [op] needs one. The record is flushed
  /// before this returns; a failure throws and the effect must not run.
  Future<void> record({
    required HostEffectOp op,
    required String path,
    required Risk risk,
  }) async {
    String? beforeHash;
    if (op.needsCheckpoint) {
      final recorder = checkpoints;
      if (recorder != null) {
        beforeHash = await recorder.capture(runId: _runId, path: path);
      }
    }
    // Invariant 5: the record reaches the disk before the effect. A failure
    // here propagates, so the caller never runs the effect (fail-closed).
    await _journal.appendHostEffect(
      _runId,
      op,
      path,
      risk,
      beforeHash: beforeHash,
    );
  }
}

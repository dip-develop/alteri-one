// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../../domain/ids.dart';
import '../../domain/messages.dart';
import '../../domain/policy.dart';
import '../../domain/ports/transcript_port.dart';

/// Records the transcript of one run (docs/spec/storage.md, section 15.6;
/// docs/adr/0029-transcript-ownership.md).
///
/// The agent loop owns the mutable message list and calls this recorder at two
/// points: after it appends an assistant turn, and after it appends a
/// tool-results batch. The recorder writes one [TranscriptEntry] per call,
/// carrying the run's taint labels at that point, and the store assigns the
/// entry's `seq`.
///
/// The transcript is a projection for resume and compaction, not a gate. A
/// write failure is swallowed: the run outcome is already decided and a lost
/// entry must not fail the run. The loop's in-memory list stays authoritative
/// for the current run.
final class TranscriptRecorder {
  /// Creates a recorder that writes to [port] for [runId].
  new(this._port, this._runId);

  /// The store the entries are written to.
  final TranscriptPort _port;

  /// The run the transcript belongs to.
  final RunId _runId;

  /// Appends [message] to the transcript with the [taints] active at this
  /// point, and returns the entry's `seq`, or `null` when the write failed.
  ///
  /// A copy of [taints] is stored, so a later change to the run's labels does
  /// not mutate an entry already written.
  Future<int?> record(
    Message message, {
    required Set<UntrustedSource> taints,
  }) async {
    try {
      return await _port.appendTranscript(
        _runId,
        message,
        taints: Set.of(taints),
      );
    } catch (_) {
      // The transcript is a projection: a lost entry must not change the run
      // outcome (ADR-0029).
      return null;
    }
  }
}

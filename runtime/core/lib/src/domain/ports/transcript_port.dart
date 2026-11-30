// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../checkpoint.dart';
import '../ids.dart';
import '../messages.dart';
import '../policy.dart';
import '../transcript.dart';

/// Port of the transcript, artifact, and checkpoint stores
/// (docs/spec/storage.md, section 15.6; docs/adr/0029-transcript-ownership.md).
///
/// The transcript is a projection for resume and compaction, not a gate. The
/// store assigns each entry's `seq` from the per-run key `{runId}:{seq:012}`;
/// artifacts are immutable and addressed by their SHA-256; checkpoints are
/// keyed `cp:{runId}:{cpId}`. Writes are flushed before they return.
abstract interface class TranscriptPort {
  /// Appends [message] to the transcript of [runId] and returns its `seq`.
  ///
  /// [taints] are the labels active at this point; the store copies them. The
  /// entry is flushed before this returns.
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  });

  /// Returns the transcript of [runId], in `seq` order.
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId);

  /// Stores [content] as an artifact and returns its reference.
  ///
  /// Identical content is stored once: an existing artifact with the same
  /// SHA-256 is reused and its bytes are not rewritten. Throws
  /// [ArtifactQuotaExceeded] when the write would exceed the configured quota;
  /// old data is never deleted to make room.
  Future<ArtifactRef> putArtifact(List<int> content);

  /// Returns the artifact content for [ref], or `null` when it is missing.
  Future<List<int>?> readArtifact(ArtifactRef ref);

  /// Returns the lowercase-hex SHA-256 of [content] without storing it.
  ///
  /// A checkpoint records the hash of a file too large to copy (the `not
  /// restorable` marker, section 15.6); the content is never written.
  Future<String> hashContent(List<int> content);

  /// The oversize threshold in bytes: content larger than this is recorded by
  /// hash with the `not restorable` marker and is not copied (section 15.6).
  int get oversizeThresholdBytes;

  /// Writes [checkpoint] and flushes it before returning.
  Future<void> putCheckpoint(Checkpoint checkpoint);

  /// Returns the checkpoints of [runId], oldest first.
  Future<List<Checkpoint>> checkpointsForRun(RunId runId);

  /// Returns the checkpoint [cpId] of [runId], or `null` when it is unknown.
  Future<Checkpoint?> checkpointById(RunId runId, String cpId);
}

/// Thrown when storing an artifact would exceed the configured artifact quota
/// (docs/spec/storage.md, section 15.6).
final class ArtifactQuotaExceeded implements Exception {
  /// Creates the error with the [limit] and the [attempted] total size.
  const new(this.limit, this.attempted);

  /// The configured quota in bytes.
  final int limit;

  /// The total size the store would reach, in bytes.
  final int attempted;

  @override
  String toString() =>
      'ArtifactQuotaExceeded: $attempted bytes exceeds the $limit byte quota';
}

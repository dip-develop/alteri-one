// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The transcript of a run: the model messages, assistant turns, and tool
/// results, in order (docs/spec/storage.md, section 15.6).
///
/// The transcript is a projection for resume and compaction, not a gate. Each
/// entry carries the run's taint labels at the point it was appended, so a
/// later compaction can propagate them to the summary (section 15.7).
library;

import 'ids.dart';
import 'messages.dart';
import 'policy.dart';

/// One entry of a run's transcript.
///
/// [seq] is the entry's position, assigned by the store from the per-run key
/// `{runId}:{seq:012}`. [taints] is the set of untrusted-source labels active
/// when the entry was appended; the recorder passes a copy, so a later change
/// to the run's labels does not mutate an entry already written.
final class TranscriptEntry(
  /// The run this entry belongs to.
  final RunId runId,

  /// The entry's position in the run, assigned by the store.
  final int seq,

  /// The message appended at this point.
  final Message message,

  /// The taint labels active when the entry was appended.
  final Set<UntrustedSource> taints,

  /// When the entry was recorded.
  final DateTime at,
);

/// A reference from a transcript entry to an artifact that holds a large tool
/// result (docs/spec/storage.md, section 15.6).
///
/// A tool result larger than the inline threshold is stored once in the
/// `artifacts` directory, addressed by its SHA-256; the transcript entry then
/// holds this reference instead of the full text.
final class ArtifactRef(
  /// The SHA-256 of the artifact content, lowercase hex.
  final String sha256,

  /// The artifact size in bytes.
  final int size,
);

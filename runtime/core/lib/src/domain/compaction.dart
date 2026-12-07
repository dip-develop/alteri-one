// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Context compaction: the journaled summary of an older range of a run's
/// transcript (docs/spec/storage.md, section 15.7; ADR-0031).
library;

import 'ids.dart';
import 'policy.dart';

/// One journaled compaction of a run.
///
/// The record shares the `seq` counter and the `steps` box with tool, model,
/// lifecycle, and host-effect records; a `kind` discriminator separates it. It
/// is written and flushed before the next model record, so a resume reads the
/// same summary the loop used (section 15.7).
///
/// [fromSeq] and [toSeq] are the first and last transcript `seq` the summary
/// replaces. [taints] is the union of the untrusted labels of that range, so a
/// later compaction or policy decision still sees the run as tainted
/// (invariant 4).
final class CompactionRecord(
  /// The run this compaction belongs to.
  final RunId runId,

  /// Journal sequence number, shared with the other record kinds.
  final int seq,

  /// First summarized transcript `seq`.
  final int fromSeq,

  /// Last summarized transcript `seq`.
  final int toSeq,

  /// The summary text fed back to the model.
  final String summary,

  /// Union of the untrusted labels of the summarized range.
  final Set<UntrustedSource> taints,

  /// When the compaction was recorded.
  final DateTime at,
);

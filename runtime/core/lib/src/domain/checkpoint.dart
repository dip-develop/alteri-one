// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A checkpoint of a `task` run: the state work can resume from
/// (docs/spec/storage.md, section 15.6; docs/spec/task-mode.md, section 29.2).
///
/// A checkpoint records the affected files (their hashes and, when small
/// enough, their contents as artifacts) and the position in the transcript, so
/// a resume continues from the right point. The owner performs the rollback;
/// the model cannot start one.
library;

import 'ids.dart';

/// One file recorded in a checkpoint.
///
/// [sha256] is the lowercase-hex SHA-256 of the file content.
/// [restorable] is `false` when the file is larger than the size threshold:
/// its content was not copied, and the owner sees the `not restorable` marker
/// instead of a restore (section 15.6).
final class CheckpointFile(
  /// The file path, normalized against the workspace root.
  final String path,

  /// The lowercase-hex SHA-256 of the file content.
  final String sha256,

  /// Whether the file content was stored and can be restored.
  final bool restorable,
) {
  /// The marker recorded for a file that was too large to copy.
  static const String notRestorableMarker = 'not restorable';
}

/// A checkpoint of one run.
final class Checkpoint(
  /// The run this checkpoint belongs to.
  final RunId runId,

  /// The checkpoint identifier, unique within the run.
  final String cpId,

  /// The files captured, in a stable order.
  final List<CheckpointFile> files,

  /// The transcript position at the time of the checkpoint.
  final int transcriptSeq,

  /// When the checkpoint was created.
  final DateTime at,
);

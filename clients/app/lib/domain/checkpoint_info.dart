// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// One file captured by a run checkpoint, mapped from the REST view so
/// presentation code never imports `alteri_one_client`.
final class CheckpointFileInfo {
  /// Creates a checkpoint file.
  const new({
    required this.path,
    required this.sha256,
    required this.restorable,
    this.marker,
  });

  /// The file path, normalized against the workspace root.
  final String path;

  /// The lowercase-hex SHA-256 of the file content.
  final String sha256;

  /// Whether the content was stored and can be restored.
  final bool restorable;

  /// The marker the owner sees when [restorable] is `false`.
  final String? marker;
}

/// A run checkpoint, mapped from `GET /v1/runs/{id}/checkpoints`.
final class CheckpointInfo {
  /// Creates a checkpoint.
  const new({
    required this.id,
    required this.files,
    required this.transcriptSeq,
    required this.at,
  });

  /// The checkpoint identifier, unique within the run.
  final String id;

  /// The captured files, in a stable order.
  final List<CheckpointFileInfo> files;

  /// The transcript position at the time of the checkpoint.
  final int transcriptSeq;

  /// When the checkpoint was created.
  final DateTime at;

  /// Whether every captured file can be restored. The daemon rejects a restore
  /// that contains a file it did not copy, so the shell disables it up front.
  bool get restorable =>
      files.every((CheckpointFileInfo file) => file.restorable);
}

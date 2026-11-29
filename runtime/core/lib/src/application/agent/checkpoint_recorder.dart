// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../../domain/ids.dart';

/// Captures a checkpoint before a write-class host effect
/// (docs/spec/task-mode.md, section 29.2).
///
/// Seam: the production recorder hashes the affected files and stores their
/// contents as artifacts (plan Step 13); this step fixes only the call order.
/// The recorder runs before the effect, and the model cannot start a rollback.
abstract interface class CheckpointRecorder {
  /// Captures the state of [path] for [runId] before the effect runs and
  /// returns the before-hash recorded in the journal, or `null` when the path
  /// has no content to hash (for example a file about to be created).
  Future<String?> capture({required RunId runId, required String path});
}

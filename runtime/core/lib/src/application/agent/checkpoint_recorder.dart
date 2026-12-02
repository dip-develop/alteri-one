// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../../domain/checkpoint.dart';
import '../../domain/host_effect.dart';
import '../../domain/ids.dart';
import '../../domain/ports/transcript_port.dart';
import '../../domain/transcript.dart';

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

/// Reads the current content of a host path for a checkpoint
/// (docs/spec/task-mode.md, section 29.2).
///
/// Seam: the production reader is backed by `dart:io` and confined to the run's
/// roots; a test supplies a map-backed reader. A `null` result means the path
/// has no content to capture (a file about to be created, or already gone).
abstract interface class HostFileReader {
  /// Returns the bytes at [path], or `null` when there is no content.
  Future<List<int>?> read(String path);
}

/// Writes content back to a host path during a restore
/// (docs/spec/task-mode.md, section 29.2).
///
/// Seam: the production writer is backed by `dart:io`; a test supplies a
/// map-backed writer. The owner initiates a restore, so the path is written as
/// recorded in the checkpoint (it was confined when the checkpoint was taken).
abstract interface class HostFileWriter {
  /// Writes [bytes] to [path], overwriting any existing file.
  Future<void> write(String path, List<int> bytes);
}

/// The production [CheckpointRecorder]: hashes the affected file, stores its
/// content as an artifact when it is small enough, and writes a [Checkpoint]
/// to the store before the effect runs (docs/spec/task-mode.md, section 29.2;
/// docs/spec/storage.md, section 15.6).
///
/// A file larger than the store's oversize threshold is recorded by hash with
/// the `not restorable` marker and its content is not copied; the owner sees
/// that restore is impossible for such a file. A path with no content (a file
/// about to be created, or one already gone) yields a `null` before-hash and
/// records no file. The checkpoint is written and flushed before this returns,
/// so it is on disk before the effect (invariant 5). One recorder serves one
/// run: it derives the next checkpoint id and the transcript position from the
/// store on each capture, so a single instance can be shared by every write of
/// the run. The model cannot start a rollback; only the owner restores.
final class StoreCheckpointRecorder implements CheckpointRecorder {
  /// Creates a recorder over [store] for [runId].
  ///
  /// [reader] reads the current content of a path; [clock] stamps the
  /// checkpoint and defaults to the current UTC time.
  new({
    required TranscriptPort store,
    required RunId runId,
    required HostFileReader reader,
    DateTime Function()? clock,
    // ignore: prefer_initializing_formals
  }) : _store = store,
       // ignore: prefer_initializing_formals
       _runId = runId,
       // ignore: prefer_initializing_formals
       _reader = reader,
       _now = clock ?? _defaultNow;

  final TranscriptPort _store;
  final RunId _runId;
  final HostFileReader _reader;
  final DateTime Function() _now;

  static DateTime _defaultNow() => DateTime.now().toUtc();

  @override
  Future<String?> capture({required RunId runId, required String path}) async {
    // A `null` result means the path has no content to capture (a file about
    // to be created, or already gone). A genuine read error propagates so the
    // checkpoint is not silently skipped (fail-closed).
    final content = await _reader.read(path);
    if (content == null) return null;

    final bool restorable = content.length <= _store.oversizeThresholdBytes;
    final String sha256;
    if (restorable) {
      // Stored once, addressed by hash; identical content is reused.
      sha256 = (await _store.putArtifact(content)).sha256;
    } else {
      // Too large to copy: record the hash only (the `not restorable` marker).
      sha256 = await _store.hashContent(content);
    }

    final transcriptSeq = (await _store.transcriptForRun(runId)).length;
    final cpId = 'cp${(await _store.checkpointsForRun(runId)).length + 1}';
    await _store.putCheckpoint(
      Checkpoint(
        _runId,
        cpId,
        [CheckpointFile(path, sha256, restorable)],
        transcriptSeq,
        _now(),
      ),
    );
    return sha256;
  }
}

/// The outcome of restoring a checkpoint (docs/spec/task-mode.md, section 29.2).
sealed class CheckpointRestoreOutcome {
  /// Base constructor of the closed outcome hierarchy.
  const new();
}

/// Every restorable file was written back.
final class CheckpointRestored extends CheckpointRestoreOutcome {
  /// Creates the restored outcome.
  const new();
}

/// A file in the checkpoint is not restorable (its content was not copied), so
/// the restore was refused; see [CheckpointFile.restorable].
final class CheckpointNotRestorable extends CheckpointRestoreOutcome {
  /// Creates the refusal for the offending [path].
  const new(this.path);

  /// The path that could not be restored.
  final String path;
}

/// The artifact content of a restorable file is missing, so the restore failed.
final class CheckpointRestoreFailed extends CheckpointRestoreOutcome {
  /// Creates the failure for the offending [path].
  const new(this.path);

  /// The path whose content could not be read.
  final String path;
}

/// Restores the files of a checkpoint (docs/spec/task-mode.md, section 29.2).
///
/// The owner performs the rollback; the model cannot start one. A file above
/// the size threshold was not copied, so a checkpoint that contains one is
/// refused rather than partially applied.
abstract interface class CheckpointRestorer {
  /// Restores the files recorded in [checkpoint], reading restorable content
  /// from the artifact store and writing it back through the host file system.
  Future<CheckpointRestoreOutcome> restore(Checkpoint checkpoint);
}

/// The file paths a run changed, built from its host-effect records
/// (docs/spec/task-mode.md, section 29.2), not from the model's words.
///
/// A write, create, or delete mutates a file; a `shell`, `processSpawn`, or
/// `artifactStore` record does not name a file, so it is excluded. The paths are
/// distinct and in first-seen order.
List<String> changedFilesFromEffects(Iterable<HostEffectRecord> effects) {
  final seen = <String>{};
  final changed = <String>[];
  for (final effect in effects) {
    if (effect.op == HostEffectOp.shell) continue;
    if (effect.op == HostEffectOp.processSpawn) continue;
    if (effect.op == HostEffectOp.artifactStore) continue;
    if (seen.add(effect.path)) changed.add(effect.path);
  }
  return changed;
}

/// The production [CheckpointRestorer]: reads each restorable file's content
/// from the artifact store and writes it back through [writer]
/// (docs/spec/task-mode.md, section 29.2; docs/spec/storage.md, section 15.6).
///
/// A checkpoint that contains a `not restorable` file is refused whole
/// ([CheckpointNotRestorable]); a missing artifact is a
/// [CheckpointRestoreFailed]. A checkpoint with no files is a
/// [CheckpointRestored] (nothing to do).
final class StoreCheckpointRestorer implements CheckpointRestorer {
  /// Creates a restorer over [store] that writes files through [writer].
  new({
    required TranscriptPort store,
    required HostFileWriter writer,
    // ignore: prefer_initializing_formals
  }) : _store = store,
       // ignore: prefer_initializing_formals
       _writer = writer;

  final TranscriptPort _store;
  final HostFileWriter _writer;

  @override
  Future<CheckpointRestoreOutcome> restore(Checkpoint checkpoint) async {
    for (final file in checkpoint.files) {
      if (!file.restorable) return CheckpointNotRestorable(file.path);
    }
    for (final file in checkpoint.files) {
      final content = await _store.readArtifact(ArtifactRef(file.sha256, 0));
      if (content == null) return CheckpointRestoreFailed(file.path);
      await _writer.write(file.path, content);
    }
    return const CheckpointRestored();
  }
}

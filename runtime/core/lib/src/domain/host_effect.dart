// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import 'ids.dart';

/// A mutating host operation an extension asked the host to perform
/// (docs/spec/task-mode.md, section 29.1; invariant 5).
///
/// Every value is a write-or-higher action: the host journals the record
/// before it runs the effect, and the write-class operations also take a
/// checkpoint first (section 29.2).
enum HostEffectOp {
  /// Overwrite an existing file.
  write,

  /// Create a new file; never overwrite an existing one.
  create,

  /// Delete a file.
  delete,

  /// Run a command as argv, without a shell.
  shell,

  /// Start a long-running child process with pipes (ADR-0033).
  processSpawn,

  /// Store binary content as an immutable, content-addressed artifact
  /// (section 15.6). The record names no file, so it takes no checkpoint.
  artifactStore;

  /// Whether the operation takes a checkpoint before it runs.
  ///
  /// [shell], [processSpawn], and [artifactStore] are excluded: their risk
  /// depends on the allowlist resolved at call time (section 29.1) or they
  /// mutate no file, so the checkpoint decision belongs to the caller that
  /// knows the effective risk, not to the op alone.
  bool get needsCheckpoint =>
      this != HostEffectOp.shell &&
      this != HostEffectOp.processSpawn &&
      this != HostEffectOp.artifactStore;
}

/// One journaled host effect (invariant 5).
///
/// The record is written and flushed before the effect runs, so a crash leaves
/// evidence of an effect that may have happened. [beforeHash] is the hash of
/// the affected file captured before a mutation; [afterHash] is `null` when the
/// record is first written and is filled once the effect completes.
final class HostEffectRecord(
  /// Journal sequence number, shared with the other record kinds.
  final int seq,

  /// The run that requested the effect.
  final RunId runId,

  /// Which mutating operation ran.
  final HostEffectOp op,

  /// The affected path, or the command argv joined for [HostEffectOp.shell].
  final String path,

  /// Effective risk of the effect.
  final Risk risk,

  /// When the record was written.
  final DateTime at,

  /// Hash of the affected file before the mutation, when one was captured.
  final String? beforeHash,

  /// Hash of the affected file after the mutation; `null` until it completes.
  final String? afterHash,
);

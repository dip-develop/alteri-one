// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// A [JournalPort] that appends host-effect records to a shared [log] and can
/// be made to fail, so a test can prove the effect never runs when journaling
/// fails.
final class _RecordingJournal implements JournalPort {
  new(this.log, {this.failHostEffect = false});

  /// The shared order log every double appends to.
  final List<String> log;

  /// When true, [appendHostEffect] throws instead of recording.
  final bool failHostEffect;

  @override
  Future<int> appendHostEffect(
    RunId runId,
    HostEffectOp op,
    String path,
    Risk risk, {
    String? beforeHash,
    String? afterHash,
  }) async {
    if (failHostEffect) {
      throw StateError('journal down');
    }
    log.add('journal');
    return log.length;
  }

  @override
  Future<List<HostEffectRecord>> hostEffectsForRun(RunId runId) async =>
      const [];

  @override
  Future<void> hostCallDenied(
    String extensionId,
    String operation,
    String permission,
  ) async {}

  @override
  Future<int> runStarted(RunId runId, String profile) async => 0;

  @override
  Future<int> runFinished(RunId runId, String state, String? result) async => 0;

  @override
  Future<int> started(RunId runId, String tool, Risk risk) async => 0;

  @override
  Future<int> modelStarted(RunId runId) async => 0;

  @override
  Future<void> denied(
    RunId runId,
    String tool,
    Risk risk,
    String reason,
  ) async {}

  @override
  Future<void> finished(
    RunId runId,
    int seq,
    InvocationStatus status,
    String? error,
  ) async {}

  @override
  Future<List<Invocation>> forRun(RunId runId) async => const [];

  @override
  Future<List<ModelCall>> modelCallsForRun(RunId runId) async => const [];

  @override
  Future<List<LifecycleRecord>> lifecycleAfter(int seq) async => const [];

  @override
  Future<int> approvalRequested(
    RunId runId,
    ApprovalId id,
    String tool,
    DateTime deadline,
  ) async => 0;

  @override
  Future<int> approvalResolved(
    ApprovalId id, {
    required bool granted,
    required String reason,
    DateTime? at,
  }) async => 0;

  @override
  Future<ApprovalRecord?> approvalById(ApprovalId id) async => null;

  @override
  Future<List<ApprovalRecord>> approvalsForRun(RunId runId) async => const [];

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) async => 0;

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) async => const [];

  @override
  Future<int> appendCompaction({
    required RunId runId,
    required int fromSeq,
    required int toSeq,
    required String summary,
    required Set<UntrustedSource> taints,
  }) async => 0;

  @override
  Future<List<CompactionRecord>> compactionsForRun(RunId runId) async =>
      const [];

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) async {}

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) async => const [];

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) async => null;
}

/// A [HostFileSystem] that records each write in the shared [log].
final class _LoggingFileSystem implements HostFileSystem {
  new(this.log);

  final List<String> log;
  int writes = 0;

  @override
  Future<List<int>> read(String path) async => const [];

  @override
  Future<void> write(String path, List<int> bytes) async {
    log.add('effect');
    writes++;
  }

  @override
  Future<void> create(String path, List<int> bytes) async {
    log.add('effect');
    writes++;
  }

  @override
  Future<void> delete(String path) async {
    log.add('effect');
  }

  @override
  Future<List<String>> list(String path) async => const [];

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      const [];
}

/// A [CheckpointRecorder] that records the capture in the shared [log].
final class _LoggingCheckpointRecorder implements CheckpointRecorder {
  new(this.log, {this.hash = 'abc123'});

  final List<String> log;
  final String hash;
  int captures = 0;

  @override
  Future<String?> capture({required RunId runId, required String path}) async {
    log.add('checkpoint');
    captures++;
    return hash;
  }
}

/// The no-op collaborators [HostApi] requires but these tests do not exercise.
final class _NoopSecrets implements SecretStore {
  @override
  Future<String?> read(String name) async => null;
}

final class _NoopNet implements HostNet {
  @override
  Future<String> get(Uri uri) async => '';
}

final class _NoopMemory implements MemoryPort {
  @override
  Future<MemoryId> store(
    MemoryDraft draft, {
    required RunId? runId,
    required bool untrusted,
  }) async => MemoryId('mem');

  @override
  Future<List<MemoryEntry>> recall(MemoryQuery query) async => const [];

  @override
  Future<void> forget(MemoryId id) async {}
}

/// Builds a [HostApi] whose write path is wired to [journal] and [recorder].
HostApi _buildApi(
  _RecordingJournal journal,
  _LoggingFileSystem files,
  _LoggingCheckpointRecorder recorder,
) => HostApi(
  permissions: EffectivePermissions(const {'host.fs:/data/out.txt'}),
  extensionId: 'workspace',
  secrets: _NoopSecrets(),
  files: files,
  net: _NoopNet(),
  memory: _NoopMemory(),
  journal: journal,
  hostEffects: HostEffectJournal(
    journal,
    RunId('run-1'),
    checkpoints: recorder,
  ),
);

void main() {
  group('HostEffectJournal', () {
    test('record is written before the effect runs', () async {
      final log = <String>[];
      final journal = _RecordingJournal(log);
      final files = _LoggingFileSystem(log);
      final recorder = _LoggingCheckpointRecorder(log);
      final api = _buildApi(journal, files, recorder);

      await api.writeFile('/data/out.txt', [1, 2, 3]);

      expect(log, ['checkpoint', 'journal', 'effect']);
      expect(files.writes, 1);
    });

    test('a journaling failure aborts the effect (fail-closed)', () async {
      final log = <String>[];
      final journal = _RecordingJournal(log, failHostEffect: true);
      final files = _LoggingFileSystem(log);
      final recorder = _LoggingCheckpointRecorder(log);
      final api = _buildApi(journal, files, recorder);

      await expectLater(
        api.writeFile('/data/out.txt', [1, 2, 3]),
        throwsA(isA<StateError>()),
      );
      expect(files.writes, 0, reason: 'the effect must not run');
    });

    test('a checkpoint is taken before a write-class effect', () async {
      final log = <String>[];
      final journal = _RecordingJournal(log);
      final files = _LoggingFileSystem(log);
      final recorder = _LoggingCheckpointRecorder(log, hash: 'deadbeef');
      final api = _buildApi(journal, files, recorder);

      await api.writeFile('/data/out.txt', [9]);

      expect(recorder.captures, 1);
      expect(log.indexOf('checkpoint'), lessThan(log.indexOf('journal')));
    });

    test('a shell op appends the record but takes no checkpoint', () async {
      final log = <String>[];
      final journal = _RecordingJournal(log);
      final recorder = _LoggingCheckpointRecorder(log);
      final hostEffects = HostEffectJournal(
        journal,
        RunId('run-1'),
        checkpoints: recorder,
      );

      await hostEffects.record(
        op: HostEffectOp.shell,
        path: 'dart analyze',
        risk: Risk.destructive,
      );

      // The checkpoint box stays empty: shell defers the checkpoint decision
      // to the caller that knows the effective risk (HostEffectOp.needsCheckpoint
      // is false for shell).
      expect(recorder.captures, 0);
      expect(log, isNot(contains('checkpoint')));
      // The host-effect record is still journaled before the effect runs.
      expect(log, contains('journal'));
    });

    test('appendHostEffect and hostEffectsForRun round-trip', () async {
      final dir = await Directory.systemTemp.createTemp('hive_host_effect_');
      final hive = await HiveJournal.open(dir.path);
      addTearDown(() async {
        await hive.close();
        await dir.delete(recursive: true);
      });
      final run = RunId('run-rt');

      final seq = await hive.appendHostEffect(
        run,
        HostEffectOp.write,
        '/data/out.txt',
        Risk.write,
        beforeHash: 'aaa',
      );
      await hive.appendHostEffect(
        run,
        HostEffectOp.shell,
        'dart analyze',
        Risk.destructive,
      );

      expect(seq, 1);
      final records = await hive.hostEffectsForRun(run);
      expect(records, hasLength(2));
      expect(records.first.op, HostEffectOp.write);
      expect(records.first.path, '/data/out.txt');
      expect(records.first.risk, Risk.write);
      expect(records.first.beforeHash, 'aaa');
      expect(records.first.afterHash, isNull);
      expect(records.last.op, HostEffectOp.shell);
      expect(records.last.risk, Risk.destructive);
    });
  });
}

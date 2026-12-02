// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Checkpoints before a write-class action and restore
/// (docs/spec/task-mode.md, section 29.2; docs/plan/M6.md Step 13).
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// One in-memory file map shared by the file-system, reader, and writer
/// adapters, so a test can read the pre-write content, run the effect, and read
/// the restored bytes through the same map.
final class _Files {
  new([Map<String, List<int>>? initial])
    : map = <String, List<int>>{...?initial};

  final Map<String, List<int>> map;
}

/// A [HostFileSystem] over [_Files] for the [HostApi] under test.
final class _Fs implements HostFileSystem {
  new(this._f);

  final _Files _f;

  @override
  Future<List<int>> read(String path) async => _f.map[path] ?? const [];

  @override
  Future<void> write(String path, List<int> bytes) async {
    _f.map[path] = bytes;
  }

  @override
  Future<void> create(String path, List<int> bytes) async {
    _f.map[path] = bytes;
  }

  @override
  Future<void> delete(String path) async {
    _f.map.remove(path);
  }

  @override
  Future<List<String>> list(String path) async => _f.map.keys.toList();

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      const [];
}

/// A [HostFileReader] over [_Files] for the checkpoint recorder.
final class _Reader implements HostFileReader {
  new(this._f);

  final _Files _f;

  @override
  Future<List<int>?> read(String path) async => _f.map[path];
}

/// A [HostFileWriter] over [_Files] for the checkpoint restorer.
final class _Writer implements HostFileWriter {
  new(this._f);

  final _Files _f;

  /// The paths written through this writer, in order.
  final List<String> writes = <String>[];

  @override
  Future<void> write(String path, List<int> bytes) async {
    writes.add(path);
    _f.map[path] = bytes;
  }
}

/// A [HostFileReader] that always fails, so a test can prove a read error
/// propagates instead of being treated as "no content".
final class _FailingReader implements HostFileReader {
  @override
  Future<List<int>?> read(String path) =>
      Future.error(StateError('read failed'));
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

void main() {
  // Each test disposes what it opens; Hive keeps a single global path and a
  // single open box per name, so two stores cannot be open at once.
  final cleanups = <Future<void> Function()>[];
  tearDown(() async {
    for (final cleanup in cleanups) {
      await cleanup();
    }
    cleanups.clear();
  });

  Future<HiveJournal> openJournal() async {
    final dir = await Directory.systemTemp.createTemp('checkpoint_');
    final journal = await HiveJournal.open(dir.path);
    cleanups.add(() async {
      await journal.close();
      await dir.delete(recursive: true);
    });
    return journal;
  }

  RunId run() => RunId('run-1');

  /// Builds a [HostApi] whose write path takes a checkpoint through [recorder].
  HostApi buildApi(
    _Files files,
    CheckpointRecorder recorder,
    JournalPort journal, {
    String path = '/data/out.txt',
  }) => HostApi(
    permissions: EffectivePermissions({'host.fs:$path'}),
    extensionId: 'workspace',
    secrets: _NoopSecrets(),
    files: _Fs(files),
    net: _NoopNet(),
    memory: _NoopMemory(),
    journal: journal,
    hostEffects: HostEffectJournal(journal, run(), checkpoints: recorder),
  );

  test(
    'a checkpoint is written and flushed before a write-class effect',
    () async {
      final journal = await openJournal();
      final store = journal.transcriptStore;
      final files = _Files({
        '/data/out.txt': [1, 2, 3],
      });
      final recorder = StoreCheckpointRecorder(
        store: store,
        runId: run(),
        reader: _Reader(files),
      );
      final api = buildApi(files, recorder, journal);

      await api.writeFile('/data/out.txt', [9, 9]);

      final checkpoints = await store.checkpointsForRun(run());
      expect(checkpoints, hasLength(1));
      final file = checkpoints.single.files.single;
      expect(file.path, '/data/out.txt');
      expect(file.restorable, isTrue);
      // The captured content is the pre-write bytes: the checkpoint ran before
      // the effect changed the file.
      final artifact = await store.readArtifact(ArtifactRef(file.sha256, 0));
      expect(artifact, [1, 2, 3]);
      // The effect still ran and changed the file.
      expect(files.map['/data/out.txt'], [9, 9]);
    },
  );

  test('a second write records a second, distinct checkpoint', () async {
    final journal = await openJournal();
    final store = journal.transcriptStore;
    final files = _Files({
      '/data/out.txt': [1],
    });
    final recorder = StoreCheckpointRecorder(
      store: store,
      runId: run(),
      reader: _Reader(files),
    );
    final api = buildApi(files, recorder, journal);

    await api.writeFile('/data/out.txt', [2]);
    await api.writeFile('/data/out.txt', [3]);

    final checkpoints = await store.checkpointsForRun(run());
    expect(checkpoints, hasLength(2));
    expect(checkpoints.map((c) => c.cpId), ['cp1', 'cp2']);
  });

  test('the host writeText path (lsp__apply_edit) takes a checkpoint first', () async {
    final journal = await openJournal();
    final store = journal.transcriptStore;
    final files = _Files({
      '/data/out.txt': [1, 2, 3],
    });
    final recorder = StoreCheckpointRecorder(
      store: store,
      runId: run(),
      reader: _Reader(files),
    );
    final api = buildApi(files, recorder, journal);

    // lsp__apply_edit writes each file through ctx.host.write, which the built-in
    // HostApiClient maps to the `write` op -> writeText. That path must flush a
    // checkpoint whose captured content is the pre-write bytes (section 29.2).
    await api.writeText('/data/out.txt', 'hello');

    final checkpoints = await store.checkpointsForRun(run());
    expect(checkpoints, hasLength(1));
    final file = checkpoints.single.files.single;
    expect(file.path, '/data/out.txt');
    final artifact = await store.readArtifact(ArtifactRef(file.sha256, 0));
    expect(artifact, [1, 2, 3]);
    expect(files.map['/data/out.txt'], utf8.encode('hello'));
  });

  test('restore writes the captured content back', () async {
    final journal = await openJournal();
    final store = journal.transcriptStore;
    final files = _Files({
      '/data/out.txt': [1, 2, 3],
    });
    final recorder = StoreCheckpointRecorder(
      store: store,
      runId: run(),
      reader: _Reader(files),
    );
    final api = buildApi(files, recorder, journal);
    await api.writeFile('/data/out.txt', [9, 9]);
    final checkpoint = (await store.checkpointsForRun(run())).single;

    // The file now holds the new content; restore puts the old content back.
    expect(files.map['/data/out.txt'], [9, 9]);
    final writer = _Writer(files);
    final restorer = StoreCheckpointRestorer(store: store, writer: writer);
    final outcome = await restorer.restore(checkpoint);

    expect(outcome, isA<CheckpointRestored>());
    expect(writer.writes, ['/data/out.txt']);
    expect(files.map['/data/out.txt'], [1, 2, 3]);
  });

  test('a reader error propagates instead of skipping the checkpoint', () async {
    final journal = await openJournal();
    final store = journal.transcriptStore;
    final recorder = StoreCheckpointRecorder(
      store: store,
      runId: run(),
      reader: _FailingReader(),
    );

    // A genuine read error is not swallowed as "no content": the capture fails
    // and no checkpoint is recorded (fail-closed).
    await expectLater(
      recorder.capture(runId: run(), path: '/data/out.txt'),
      throwsA(isA<StateError>()),
    );
    expect(await store.checkpointsForRun(run()), isEmpty);
  });

  test(
    'an oversize file is recorded not restorable and restore refuses',
    () async {
      // A 4-byte threshold: the 6-byte file below is too large to copy. Open
      // the store directly (no journal) so the threshold is the only store.
      final dir = await Directory.systemTemp.createTemp('checkpoint_');
      final store = await HiveTranscriptStore.open(
        dir.path,
        oversizeThresholdBytes: 4,
      );
      cleanups.add(() async {
        await store.close();
        await dir.delete(recursive: true);
      });

      final files = _Files({
        '/data/big.bin': [1, 2, 3, 4, 5, 6],
      });
      final recorder = StoreCheckpointRecorder(
        store: store,
        runId: run(),
        reader: _Reader(files),
      );
      final hash = await recorder.capture(runId: run(), path: '/data/big.bin');
      expect(hash, isNotNull);

      final checkpoint = (await store.checkpointsForRun(run())).single;
      final file = checkpoint.files.single;
      expect(file.restorable, isFalse);
      expect(file.sha256, isNotEmpty);
      // The content was not copied: the artifact is absent.
      expect(await store.readArtifact(ArtifactRef(file.sha256, 0)), isNull);
      expect(CheckpointFile.notRestorableMarker, 'not restorable');

      final restorer = StoreCheckpointRestorer(
        store: store,
        writer: _Writer(files),
      );
      final outcome = await restorer.restore(checkpoint);
      expect(outcome, isA<CheckpointNotRestorable>());
    },
  );

  group('changedFilesFromEffects', () {
    test('lists distinct file paths and excludes non-file ops', () {
      final effects = <HostEffectRecord>[
        HostEffectRecord(
          1,
          run(),
          HostEffectOp.write,
          '/data/a.txt',
          Risk.write,
          DateTime.utc(2026),
          null,
          null,
        ),
        HostEffectRecord(
          2,
          run(),
          HostEffectOp.write,
          '/data/a.txt',
          Risk.write,
          DateTime.utc(2026),
          null,
          null,
        ),
        HostEffectRecord(
          3,
          run(),
          HostEffectOp.delete,
          '/data/b.txt',
          Risk.destructive,
          DateTime.utc(2026),
          null,
          null,
        ),
        HostEffectRecord(
          4,
          run(),
          HostEffectOp.shell,
          'dart test',
          Risk.destructive,
          DateTime.utc(2026),
          null,
          null,
        ),
        HostEffectRecord(
          5,
          run(),
          HostEffectOp.processSpawn,
          'server --stdio',
          Risk.destructive,
          DateTime.utc(2026),
          null,
          null,
        ),
        HostEffectRecord(
          6,
          run(),
          HostEffectOp.artifactStore,
          'artifact',
          Risk.write,
          DateTime.utc(2026),
          null,
          null,
        ),
      ];

      // Built from the journal's records, not the model's words; distinct and
      // in first-seen order, with the shell, processSpawn, and artifactStore
      // records excluded (they name no file).
      expect(changedFilesFromEffects(effects), ['/data/a.txt', '/data/b.txt']);
    });
  });
}

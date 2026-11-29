// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('HiveTranscriptStore', () {
    late Directory dir;
    late HiveTranscriptStore store;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hive_transcript_');
      store = await HiveTranscriptStore.open(dir.path);
    });

    tearDown(() async {
      await store.close();
      await dir.delete(recursive: true);
    });

    test('transcript round-trips in seq order with taints', () async {
      final run = RunId('run-a');
      final taint = UntrustedSource('web');
      final s1 = await store.appendTranscript(
        run,
        Message.user('hello'),
        taints: {taint},
      );
      final s2 = await store.appendTranscript(
        run,
        Message.assistant('hi'),
        taints: const {},
      );
      expect(s1, 1);
      expect(s2, 2);

      final entries = await store.transcriptForRun(run);
      expect(entries, hasLength(2));
      expect(entries.first.seq, 1);
      expect(entries.first.message.text, 'hello');
      expect(entries.first.taints, {taint});
      expect(entries.last.message.role, MessageRole.assistant);
      expect(entries.last.taints, isEmpty);
    });

    test('transcript filters by run and survives reopen', () async {
      final r1 = RunId('run-1');
      final r2 = RunId('run-2');
      await store.appendTranscript(r1, Message.user('a'), taints: const {});
      await store.appendTranscript(r2, Message.user('b'), taints: const {});
      await store.close();
      store = await HiveTranscriptStore.open(dir.path);

      final list1 = await store.transcriptForRun(r1);
      final list2 = await store.transcriptForRun(r2);
      expect(list1, hasLength(1));
      expect(list2, hasLength(1));
      expect(list1.first.message.text, 'a');
      expect(list2.first.message.text, 'b');
      final next = await store.appendTranscript(
        r1,
        Message.user('c'),
        taints: const {},
      );
      expect(next, 2);
    });

    test('artifacts deduplicate by hash', () async {
      final content = <int>[104, 101, 108, 108, 111];
      final first = await store.putArtifact(content);
      final second = await store.putArtifact(content);
      expect(first.sha256, second.sha256);
      final read = await store.readArtifact(first);
      expect(read, content);

      final files = Directory('${dir.path}${Platform.pathSeparator}artifacts')
          .listSync();
      expect(files, hasLength(1));
    });

    test('artifact quota rejects a write that would exceed it', () async {
      final quotaDir = await Directory.systemTemp.createTemp('hive_quota_');
      final small = await HiveTranscriptStore.open(
        quotaDir.path,
        quotaBytes: 4,
      );
      addTearDown(() async {
        await small.close();
        await quotaDir.delete(recursive: true);
      });
      final kept = await small.putArtifact([1, 2]);
      await expectLater(
        small.putArtifact([3, 4, 5]),
        throwsA(isA<ArtifactQuotaExceeded>()),
      );
      // Old data is never deleted to make room.
      expect(await small.readArtifact(kept), [1, 2]);
    });

    test('custom oversize threshold is honored', () async {
      final thresholdDir = await Directory.systemTemp.createTemp(
        'hive_threshold_',
      );
      final custom = await HiveTranscriptStore.open(
        thresholdDir.path,
        oversizeThresholdBytes: 1024,
      );
      addTearDown(() async {
        await custom.close();
        await thresholdDir.delete(recursive: true);
      });
      expect(custom.oversizeThresholdBytes, 1024);
      expect(
        custom.oversizeThresholdBytes,
        isNot(HiveTranscriptStore.defaultOversizeThresholdBytes),
      );
    });

    test(
      'oversize file is recorded by hash with not-restorable marker',
      () async {
        final run = RunId('run-task');
        final checkpoint = Checkpoint(
          run,
          'cp1',
          [
            CheckpointFile('big.bin', 'abc123', false),
            CheckpointFile('small.txt', 'def456', true),
          ],
          7,
          DateTime.utc(2026),
        );
        await store.putCheckpoint(checkpoint);

        final read = await store.checkpointById(run, 'cp1');
        expect(read, isNotNull);
        expect(read!.transcriptSeq, 7);
        // The oversize file keeps its hash but is not restorable; the marker is
        // the documented `not restorable` (section 15.6).
        expect(read.files.first.path, 'big.bin');
        expect(read.files.first.sha256, 'abc123');
        expect(read.files.first.restorable, isFalse);
        expect(CheckpointFile.notRestorableMarker, 'not restorable');
        expect(read.files.last.restorable, isTrue);

        final all = await store.checkpointsForRun(run);
        expect(all, hasLength(1));
        expect(all.single.cpId, 'cp1');
      },
    );
  });
}

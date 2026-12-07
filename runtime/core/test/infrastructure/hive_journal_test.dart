// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:hive_ce/hive.dart';
import 'package:test/test.dart';

void main() {
  group('HiveJournal', () {
    late Directory dir;
    late HiveJournal journal;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hive_journal_');
      journal = await HiveJournal.open(dir.path);
    });

    tearDown(() async {
      await journal.close();
      await dir.delete(recursive: true);
    });

    test('seq increases across calls', () async {
      final run = RunId('run-a');
      final s1 = await journal.started(run, 'tool', Risk.read);
      await journal.denied(run, 'tool2', Risk.write, 'nope');
      expect(s1, 1);
      final s2 = await journal.started(run, 'tool3', Risk.read);
      expect(s2, 3);
    });

    test('persists across reopen', () async {
      final run = RunId('run-a');
      final seq = await journal.started(run, 'tool', Risk.read);
      await journal.finished(run, seq, InvocationStatus.succeeded, null);
      await journal.close();
      journal = await HiveJournal.open(dir.path);
      final invs = await journal.forRun(run);
      expect(invs, hasLength(1));
      expect(invs.first.status, InvocationStatus.succeeded);
      final next = await journal.started(run, 't', Risk.read);
      expect(next, 2);
    });

    test('forRun filters by run', () async {
      final r1 = RunId('run-1');
      final r2 = RunId('run-2');
      await journal.started(r1, 'a', Risk.read);
      await journal.started(r2, 'b', Risk.read);
      final list1 = await journal.forRun(r1);
      final list2 = await journal.forRun(r2);
      expect(list1, hasLength(1));
      expect(list2, hasLength(1));
      expect(list1.first.tool, 'a');
      expect(list2.first.tool, 'b');
    });

    test('concurrent started calls get unique seq values', () async {
      final run = RunId('run-c');
      final seqs = await Future.wait([
        for (var i = 0; i < 10; i++) journal.started(run, 'tool$i', Risk.read),
      ]);

      expect(seqs.toSet(), hasLength(10));
      final invs = await journal.forRun(run);
      expect(invs, hasLength(10));
      expect(invs.map((i) => i.seq).toSet(), seqs.toSet());

      // The counter is durable before the step record, so a reopen continues
      // past the highest seq instead of reusing one (storage.md, 15.2).
      final highest = seqs.reduce((a, b) => a > b ? a : b);
      await journal.close();
      journal = await HiveJournal.open(dir.path);
      final next = await journal.started(run, 'after', Risk.read);
      expect(next, greaterThan(highest));
    });

    test('writes a denied record with status, risk, and reason', () async {
      final run = RunId('run-deny');
      await journal.denied(run, 'ext__post', Risk.external, 'policy');

      final inv = (await journal.forRun(run)).single;
      expect(inv.tool, 'ext__post');
      expect(inv.status, InvocationStatus.denied);
      expect(inv.risk, Risk.external);
      expect(inv.error, 'policy');
    });

    test('finished throws for an unknown seq', () async {
      await expectLater(
        journal.finished(
          RunId('run-missing'),
          99,
          InvocationStatus.succeeded,
          null,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test(
      'modelStarted and finished record one successful model call',
      () async {
        final run = RunId('run-model');
        final seq = await journal.modelStarted(run);
        final startedAt = (await journal.modelCallsForRun(run)).single.at;
        await journal.finished(run, seq, InvocationStatus.succeeded, null);

        final calls = await journal.modelCallsForRun(run);
        expect(calls, hasLength(1));
        expect(calls.single.seq, seq);
        expect(calls.single.runId, run);
        expect(calls.single.status, InvocationStatus.succeeded);
        expect(calls.single.at, startedAt);
        expect(calls.single.error, isNull);
      },
    );

    test(
      'model and tool records share the seq counter and filter apart',
      () async {
        final run = RunId('run-mixed');
        final model1 = await journal.modelStarted(run);
        final tool = await journal.started(run, 'ext__post', Risk.read);
        final model2 = await journal.modelStarted(run);
        expect(model1, 1);
        expect(tool, 2);
        expect(model2, 3);

        final tools = await journal.forRun(run);
        expect(tools.map((i) => i.seq), [tool]);
        expect(tools.single.tool, 'ext__post');

        final models = await journal.modelCallsForRun(run);
        expect(models.map((m) => m.seq), [model1, model2]);
      },
    );

    test('forRun ignores model records', () async {
      final run = RunId('run-model-only');
      await journal.modelStarted(run);

      expect(await journal.forRun(run), isEmpty);
    });

    test('reads a record without kind as a tool invocation', () async {
      final run = RunId('run-legacy');
      await journal.close();
      Hive.init(dir.path);
      final steps = await Hive.openLazyBox<String>('steps');
      await steps.put(
        'run-legacy:000000000001',
        jsonEncode(<String, Object?>{
          'v': 1,
          'seq': 1,
          'runId': 'run-legacy',
          'tool': 'ext__post',
          'risk': Risk.write.name,
          'status': InvocationStatus.started.name,
          'at': DateTime.now().toIso8601String(),
          'error': null,
        }),
      );
      await steps.flush();
      await steps.close();
      journal = await HiveJournal.open(dir.path);

      final inv = (await journal.forRun(run)).single;
      expect(inv.tool, 'ext__post');
      expect(inv.seq, 1);
      expect(await journal.modelCallsForRun(run), isEmpty);
    });

    test('writes an approval request and resolves it', () async {
      final run = RunId('run-appr');
      final deadline = DateTime.utc(2026, 1, 1, 12);
      await journal.approvalRequested(
        run,
        ApprovalId('run-appr:0'),
        'ext__save',
        deadline,
      );

      final pending = await journal.approvalById(ApprovalId('run-appr:0'));
      expect(pending, isNotNull);
      expect(pending!.runId, run);
      expect(pending.tool, 'ext__save');
      expect(pending.deadline, deadline);
      expect(pending.granted, isNull);
      expect(pending.decidedAt, isNull);
      expect(pending.reason, isNull);

      await journal.approvalResolved(
        ApprovalId('run-appr:0'),
        granted: true,
        reason: 'granted',
      );

      final resolved = await journal.approvalById(ApprovalId('run-appr:0'));
      expect(resolved!.granted, isTrue);
      expect(resolved.reason, 'granted');
      expect(resolved.decidedAt, isNotNull);
    });

    test('approvalResolved records the reason of a refusal', () async {
      final run = RunId('run-deny');
      await journal.approvalRequested(
        run,
        ApprovalId('run-deny:0'),
        'ext__post',
        DateTime.utc(2026, 1, 4),
      );

      await journal.approvalResolved(
        ApprovalId('run-deny:0'),
        granted: false,
        reason: 'refused',
      );

      final record = (await journal.approvalsForRun(run)).single;
      expect(record.granted, isFalse);
      expect(record.reason, 'refused');
      expect(record.decidedAt, isNotNull);
    });

    test('approvalsForRun filters by run', () async {
      await journal.approvalRequested(
        RunId('run-a'),
        ApprovalId('run-a:0'),
        'ext__a',
        DateTime.utc(2026, 1, 2),
      );
      await journal.approvalRequested(
        RunId('run-b'),
        ApprovalId('run-b:0'),
        'ext__b',
        DateTime.utc(2026, 1, 3),
      );

      final list = await journal.approvalsForRun(RunId('run-a'));
      expect(list, hasLength(1));
      expect(list.single.id, ApprovalId('run-a:0'));
      expect(list.single.tool, 'ext__a');
    });

    test('an approval request survives close and reopen', () async {
      final run = RunId('run-reopen');
      await journal.approvalRequested(
        run,
        ApprovalId('run-reopen:0'),
        'ext__save',
        DateTime.utc(2026, 1, 5),
      );
      await journal.close();
      journal = await HiveJournal.open(dir.path);

      final record = (await journal.approvalsForRun(run)).single;
      expect(record.tool, 'ext__save');
      expect(await journal.approvalById(ApprovalId('missing')), isNull);
    });

    test('model records survive close and reopen', () async {
      final run = RunId('run-model-reopen');
      final seq = await journal.modelStarted(run);
      await journal.finished(
        run,
        seq,
        InvocationStatus.failed,
        'provider error',
      );
      await journal.close();
      journal = await HiveJournal.open(dir.path);

      final call = (await journal.modelCallsForRun(run)).single;
      expect(call.seq, seq);
      expect(call.status, InvocationStatus.failed);
      expect(call.error, 'provider error');
      final next = await journal.modelStarted(run);
      expect(next, seq + 1);
    });

    test(
      'writes a compaction record before the next model record and flushes',
      () async {
        final run = RunId('run-compact');
        final compactSeq = await journal.appendCompaction(
          runId: run,
          fromSeq: 1,
          toSeq: 6,
          summary: 'older turns',
          taints: {UntrustedSource('web__fetch')},
        );
        final modelSeq = await journal.modelStarted(run);
        expect(modelSeq, compactSeq + 1);

        // Closing flushes everything; a reopen sees the summary the resume
        // path reads before the next model call.
        await journal.close();
        journal = await HiveJournal.open(dir.path);

        final record = (await journal.compactionsForRun(run)).single;
        expect(record.runId, run);
        expect(record.seq, compactSeq);
        expect(record.fromSeq, 1);
        expect(record.toSeq, 6);
        expect(record.summary, 'older turns');
        expect(record.taints, {UntrustedSource('web__fetch')});
      },
    );

    test('forRun and modelCallsForRun skip compaction records', () async {
      final run = RunId('run-compact-skip');
      final tool = await journal.started(run, 'ext__a', Risk.read);
      await journal.appendCompaction(
        runId: run,
        fromSeq: 1,
        toSeq: 2,
        summary: 'summary',
        taints: const {},
      );
      final model = await journal.modelStarted(run);

      expect(await journal.forRun(run), hasLength(1));
      expect((await journal.forRun(run)).single.seq, tool);
      expect((await journal.modelCallsForRun(run)).single.seq, model);
    });

    test('reopen keeps the compaction seq order', () async {
      final run = RunId('run-compact-order');
      final first = await journal.appendCompaction(
        runId: run,
        fromSeq: 1,
        toSeq: 4,
        summary: 'first',
        taints: const {},
      );
      final second = await journal.appendCompaction(
        runId: run,
        fromSeq: 5,
        toSeq: 9,
        summary: 'second',
        taints: {UntrustedSource('workspace__read')},
      );
      expect(first, lessThan(second));

      await journal.close();
      journal = await HiveJournal.open(dir.path);

      final records = await journal.compactionsForRun(run);
      expect(records.map((r) => r.seq), [first, second]);
      expect(records.map((r) => r.fromSeq), [1, 5]);
      expect(records.map((r) => r.summary), ['first', 'second']);
    });

    test(
      'skips a corrupt or non-compaction record instead of throwing',
      () async {
        final run = RunId('run-corrupt');
        await journal.close();
        Hive.init(dir.path);
        final steps = await Hive.openLazyBox<String>('steps');
        await steps.put('run-corrupt:000000000001', 'not json');
        await steps.put(
          'run-corrupt:000000000002',
          jsonEncode(<String, Object?>{'v': 1, 'kind': 'unknown', 'seq': 2}),
        );
        await steps.put(
          'run-corrupt:000000000003',
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'compaction',
            'seq': 3,
            'runId': 'run-corrupt',
            'fromSeq': 1,
            'toSeq': 2,
            'taints': <Object?>[],
            'at': DateTime.utc(2026).toIso8601String(),
          }),
        );
        await steps.put(
          'run-corrupt:000000000004',
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'compaction',
            'seq': 4,
            'runId': 'run-corrupt',
            'fromSeq': 3,
            'toSeq': 6,
            'summary': 'kept',
            'taints': <Object?>['web__fetch'],
            'at': DateTime.utc(2026, 1, 2).toIso8601String(),
          }),
        );
        await steps.flush();
        await steps.close();
        journal = await HiveJournal.open(dir.path);

        final records = await journal.compactionsForRun(run);
        expect(records, hasLength(1));
        expect(records.single.seq, 4);
        expect(records.single.summary, 'kept');
      },
    );

    test('run lifecycle records round-trip with their payload', () async {
      final run = RunId('run-life');
      final started = await journal.runStarted(run, 'chat');
      final finished = await journal.runFinished(run, 'completed', 'all done');

      final records = await journal.lifecycleAfter(0);
      expect(records, hasLength(2));
      expect(records.first.seq, started);
      expect(records.first.event, LifecycleEvent.runStarted);
      expect(records.first.runId, run);
      expect(records.first.profile, 'chat');
      expect(records.last.seq, finished);
      expect(records.last.event, LifecycleEvent.runFinished);
      expect(records.last.state, 'completed');
      expect(records.last.result, 'all done');
      expect(records.last.profile, isNull);
    });

    test('lifecycle, tool, and model records share one seq counter', () async {
      final run = RunId('run-shared');
      final started = await journal.runStarted(run, 'task');
      final model = await journal.modelStarted(run);
      final tool = await journal.started(run, 'ext__a', Risk.read);
      final finished = await journal.runFinished(run, 'completed', null);
      expect([started, model, tool, finished], [1, 2, 3, 4]);

      // The three kinds filter apart, so a run projection is unaffected.
      expect((await journal.forRun(run)).map((i) => i.seq), [tool]);
      expect((await journal.modelCallsForRun(run)).map((c) => c.seq), [model]);
      expect((await journal.lifecycleAfter(0)).map((r) => r.seq), [
        started,
        finished,
      ]);
    });

    test(
      'lifecycleAfter returns only records after since, in seq order',
      () async {
        final first = RunId('run-after-a');
        final second = RunId('run-after-b');
        final s1 = await journal.runStarted(first, 'chat');
        await journal.runFinished(first, 'completed', null);
        final s2 = await journal.runStarted(second, 'task');

        final afterFirst = await journal.lifecycleAfter(s1);
        expect(afterFirst, hasLength(2));
        expect(afterFirst.map((r) => r.seq), [s1 + 1, s2]);
        expect(afterFirst.map((r) => r.runId), [first, second]);

        expect(await journal.lifecycleAfter(s2), isEmpty);
        // A `since` past the end is empty, not an error.
        expect(await journal.lifecycleAfter(s2 + 100), isEmpty);
      },
    );

    test('lifecycle records survive close and reopen', () async {
      final run = RunId('run-life-reopen');
      final started = await journal.runStarted(run, 'chat');
      final finished = await journal.runFinished(run, 'failed', null);
      await journal.close();
      journal = await HiveJournal.open(dir.path);

      final records = await journal.lifecycleAfter(0);
      expect(records.map((r) => r.seq), [started, finished]);
      expect(records.last.state, 'failed');
      // The counter continues past the lifecycle records.
      final next = await journal.runStarted(run, 'chat');
      expect(next, finished + 1);
    });

    test('approval lifecycle records carry the approval payload', () async {
      final run = RunId('run-appr-life');
      final requested = await journal.approvalRequested(
        run,
        ApprovalId('run-appr-life:0'),
        'ext__save',
        DateTime.utc(2026, 1, 1, 12),
      );
      final resolved = await journal.approvalResolved(
        ApprovalId('run-appr-life:0'),
        granted: true,
        reason: 'granted',
      );

      final records = await journal.lifecycleAfter(0);
      expect(records.map((r) => r.seq), [requested, resolved]);
      final request = records.first;
      expect(request.event, LifecycleEvent.approvalRequested);
      expect(request.approvalId, ApprovalId('run-appr-life:0'));
      expect(request.tool, 'ext__save');
      final decision = records.last;
      expect(decision.event, LifecycleEvent.approvalResolved);
      expect(decision.approvalId, ApprovalId('run-appr-life:0'));
      expect(decision.granted, isTrue);
      // The approvals box record is still written alongside the lifecycle one.
      final approval = await journal.approvalById(
        ApprovalId('run-appr-life:0'),
      );
      expect(approval!.granted, isTrue);
      expect(approval.reason, 'granted');
    });
  });
}

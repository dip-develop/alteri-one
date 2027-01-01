// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import 'agent_fakes.dart';

/// A [JournalPort] that delegates to [inner] but always fails [finished], so a
/// test can prove the decorator neither masks nor rewrites the outcome.
final class _FinishFailsJournal implements JournalPort {
  /// Wraps [inner].
  new(this._inner);

  /// The journal that records everything but the outcome.
  final FakeJournal _inner;

  @override
  Future<int> runStarted(RunId runId, String profile) =>
      _inner.runStarted(runId, profile);

  @override
  Future<int> runFinished(RunId runId, String state, String? result) =>
      _inner.runFinished(runId, state, result);

  @override
  Future<int> started(RunId runId, String tool, Risk risk) =>
      _inner.started(runId, tool, risk);

  @override
  Future<int> modelStarted(RunId runId) => _inner.modelStarted(runId);

  @override
  Future<void> denied(RunId runId, String tool, Risk risk, String reason) =>
      _inner.denied(runId, tool, risk, reason);

  @override
  Future<void> hostCallDenied(
    String extensionId,
    String operation,
    String permission,
  ) => _inner.hostCallDenied(extensionId, operation, permission);

  @override
  Future<void> finished(
    RunId runId,
    int seq,
    InvocationStatus status,
    String? error,
  ) => Future.error(StateError('journal unavailable'));

  @override
  Future<List<Invocation>> forRun(RunId runId) => _inner.forRun(runId);

  @override
  Future<List<ModelCall>> modelCallsForRun(RunId runId) =>
      _inner.modelCallsForRun(runId);

  @override
  Future<List<LifecycleRecord>> lifecycleAfter(int seq) =>
      _inner.lifecycleAfter(seq);

  @override
  Future<int> approvalRequested(
    RunId runId,
    ApprovalId id,
    String tool,
    DateTime deadline,
  ) => _inner.approvalRequested(runId, id, tool, deadline);

  @override
  Future<int> approvalResolved(
    ApprovalId id, {
    required bool granted,
    required String reason,
    DateTime? at,
  }) => _inner.approvalResolved(id, granted: granted, reason: reason, at: at);

  @override
  Future<ApprovalRecord?> approvalById(ApprovalId id) =>
      _inner.approvalById(id);

  @override
  Future<List<ApprovalRecord>> approvalsForRun(RunId runId) =>
      _inner.approvalsForRun(runId);

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) => _inner.appendTranscript(runId, message, taints: taints);

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) =>
      _inner.transcriptForRun(runId);

  @override
  Future<int> appendCompaction({
    required RunId runId,
    required int fromSeq,
    required int toSeq,
    required String summary,
    required Set<UntrustedSource> taints,
  }) => _inner.appendCompaction(
    runId: runId,
    fromSeq: fromSeq,
    toSeq: toSeq,
    summary: summary,
    taints: taints,
  );

  @override
  Future<List<CompactionRecord>> compactionsForRun(RunId runId) =>
      _inner.compactionsForRun(runId);

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) =>
      _inner.putCheckpoint(checkpoint);

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) =>
      _inner.checkpointsForRun(runId);

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) =>
      _inner.checkpointById(runId, cpId);

  @override
  Future<int> appendHostEffect(
    RunId runId,
    HostEffectOp op,
    String path,
    Risk risk, {
    String? beforeHash,
    String? afterHash,
  }) => _inner.appendHostEffect(
    runId,
    op,
    path,
    risk,
    beforeHash: beforeHash,
    afterHash: afterHash,
  );

  @override
  Future<List<HostEffectRecord>> hostEffectsForRun(RunId runId) =>
      _inner.hostEffectsForRun(runId);
}

/// A [LlmPort] whose calls never complete, so only a timeout can end them.
final class _NeverLlm implements LlmPort {
  int calls = 0;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) {
    calls++;
    return Completer<Turn>().future;
  }
}

/// A turn with a final reply and no tool calls.
Turn _finalTurn(String text) => Turn(text, Message.assistant(text), const []);

void main() {
  group('JournalingLlm', () {
    test(
      'journals the start, then calls the provider, then records success',
      () async {
        final events = EventLog();
        final journal = FakeJournal(events);
        final turn = _finalTurn('hi there');
        final llm = FakeLlm((call, messages) => turn, events);
        final decorator = JournalingLlm(llm, journal, RunId('run-1'));

        final result = await decorator.complete(
          messages: [Message.user('hello')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        );

        expect(
          result,
          same(turn),
          reason: 'the provider turn is passed through',
        );
        expect(events.entries, [
          'journal.modelStarted',
          'llm.complete 0',
          'journal.finished succeeded',
        ]);
        expect(journal.records, ['modelStarted', 'finished succeeded 1']);
        expect(llm.requests, hasLength(1));
      },
    );

    test('records a failure and rethrows the same error object', () async {
      final journal = FakeJournal();
      final error = StateError('provider down');
      final llm = FakeLlm((call, messages) => throw error);
      final decorator = JournalingLlm(llm, journal, RunId('run-1'));

      await expectLater(
        decorator.complete(
          messages: [Message.user('hello')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        ),
        throwsA(same(error)),
      );

      expect(journal.records, [
        'modelStarted',
        'finished failed 1 StateError: Bad state: provider down',
      ]);
      expect(llm.requests, hasLength(1));
    });

    test('bounds and marks a long provider error in the journal', () async {
      final journal = FakeJournal();
      final error = StateError('SECRET-PROMPT ${'x' * 400}');
      final llm = FakeLlm((call, messages) => throw error);
      final decorator = JournalingLlm(llm, journal, RunId('run-1'));

      await expectLater(
        decorator.complete(
          messages: [Message.user('SECRET-PROMPT')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        ),
        throwsA(same(error)),
      );

      final record = journal.records.singleWhere(
        (entry) => entry.startsWith('finished'),
      );
      final stored = record.substring('finished failed 1 '.length);
      expect(stored, endsWith('…'), reason: 'a cut message is marked');
      expect(
        stored.length,
        lessThanOrEqualTo(201),
        reason: 'the journaled error stays bounded at 200 chars plus the mark',
      );
    });

    test('rethrows the same long error object after bounding it', () async {
      final journal = FakeJournal();
      final error = StateError('SECRET-PROMPT ${'x' * 400}');
      final llm = FakeLlm((call, messages) => throw error);
      final decorator = JournalingLlm(llm, journal, RunId('run-1'));

      await expectLater(
        decorator.complete(
          messages: [Message.user('SECRET-PROMPT')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        ),
        throwsA(same(error)),
      );

      expect(llm.requests, hasLength(1));
    });

    test('does not call the provider when the start record fails', () async {
      final journal = FakeJournal()..failOnModelStarted = true;
      final llm = FakeLlm(
        (call, messages) => fail('the provider must not run'),
      );
      final decorator = JournalingLlm(llm, journal, RunId('run-1'));

      await expectLater(
        decorator.complete(
          messages: [Message.user('hello')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        ),
        throwsA(isA<StateError>()),
      );

      expect(llm.requests, isEmpty);
      expect(journal.records, isEmpty);
    });

    test(
      'propagates a success record failure without rewriting the outcome',
      () async {
        final inner = FakeJournal();
        final journal = _FinishFailsJournal(inner);
        final turn = _finalTurn('hi there');
        final llm = FakeLlm((call, messages) => turn);
        final decorator = JournalingLlm(llm, journal, RunId('run-1'));

        await expectLater(
          decorator.complete(
            messages: [Message.user('hello')],
            tools: const [],
            maxOutputTokens: fakeRun().budget.maxOutputTokens,
          ),
          throwsA(isA<StateError>()),
        );

        expect(inner.records, ['modelStarted']);
        expect(llm.requests, hasLength(1));
      },
    );

    test('keeps the model error when the failure record also fails', () async {
      final inner = FakeJournal();
      final journal = _FinishFailsJournal(inner);
      final error = StateError('provider down');
      final llm = FakeLlm((call, messages) => throw error);
      final decorator = JournalingLlm(llm, journal, RunId('run-1'));

      await expectLater(
        decorator.complete(
          messages: [Message.user('hello')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        ),
        throwsA(same(error)),
      );

      expect(inner.records, ['modelStarted']);
    });

    test('journals one failed record per timed-out attempt in the chain', () async {
      final journal = FakeJournal();
      final raw = _NeverLlm();
      final chain = RedactingLlm(
        RetryingLlm(
          JournalingLlm(
            TimedLlm(raw, const Duration(milliseconds: 5)),
            journal,
            RunId('run-1'),
          ),
          attempts: 2,
        ),
        secrets: const [],
      );

      await expectLater(
        chain.complete(
          messages: [Message.user('hello')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        ),
        throwsA(isA<LlmUnavailable>()),
      );

      // Retrying is outside journaling, so every attempt has its own start and
      // failed record; the retry does not hide the timed-out attempt.
      expect(raw.calls, 3);
      expect(journal.modelStarts, 3);
      final calls = await journal.modelCallsForRun(RunId('run-1'));
      expect(calls, hasLength(3));
      expect(
        calls.map((call) => call.status),
        everyElement(InvocationStatus.failed),
      );
      expect(
        calls.map((call) => call.error),
        everyElement(contains('model call timed out')),
      );
    });

    test('redacts a configured secret from the journalled error', () async {
      final journal = FakeJournal();
      const error = LlmUnavailable(500, 'api key sekret rejected');
      final llm = FakeLlm((call, messages) => throw error);
      final decorator = JournalingLlm(
        llm,
        journal,
        RunId('run-1'),
        redactionSecrets: const ['sekret'],
      );

      await expectLater(
        decorator.complete(
          messages: [Message.user('hello')],
          tools: const [],
          maxOutputTokens: fakeRun().budget.maxOutputTokens,
        ),
        throwsA(same(error)),
      );

      final joined = journal.records.join('|');
      expect(joined, contains('[redacted]'));
      expect(joined, isNot(contains('sekret')));
    });

    test('journals only metadata, never prompt or reply text', () async {
      final journal = FakeJournal();
      final llm = FakeLlm((call, messages) => _finalTurn('SECRET-REPLY'));
      final decorator = JournalingLlm(llm, journal, RunId('run-1'));

      await decorator.complete(
        messages: [Message.user('SECRET-PROMPT')],
        tools: const [],
        maxOutputTokens: fakeRun().budget.maxOutputTokens,
      );

      expect(journal.records, ['modelStarted', 'finished succeeded 1']);
      final joined = journal.records.join('|');
      expect(joined, isNot(contains('SECRET-PROMPT')));
      expect(joined, isNot(contains('SECRET-REPLY')));
    });
  });
}

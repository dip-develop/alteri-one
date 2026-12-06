// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The daemon's default approval channel: it observes the shared sink's
/// run-scoped registrations and answers each prompt exactly once
/// (docs/adr/0045-api-approval-transport.md).
library;

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import '../agent_fakes.dart';

void main() {
  final runA = RunId('run-1');
  // A subtask id that shares a prefix with `runA`: exact matching must not
  // answer it from the parent's decision.
  final runB = RunId('run-1:step:2');

  ApprovalPrompt prompt(RunId runId) => ApprovalPrompt(
    runId,
    'ext__save',
    const {'q': 'x'},
    DateTime.now().toUtc().add(const Duration(minutes: 1)),
  );

  test('delivers an approve and a refuse through the sink', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(channel.dispose);
    addTearDown(sink.close);

    final approval = ApprovalId('run-1:exec:0');
    final registered = sink.register(approval, runId: runA);
    final answer = channel.askApproval(prompt(runA));

    expect(sink.decide(approval, true), ApprovalDecisionSinkOutcome.applied);
    expect(await registered, isTrue);
    expect(await answer, isTrue);

    final refusal = ApprovalId('run-1:exec:1');
    final refusedRegistration = sink.register(refusal, runId: runA);
    final refused = channel.askApproval(prompt(runA));

    expect(sink.decide(refusal, false), ApprovalDecisionSinkOutcome.applied);
    expect(await refusedRegistration, isFalse);
    expect(await refused, isFalse);
  });

  test('an abandoned ask answers false', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(channel.dispose);
    addTearDown(sink.close);

    final approval = ApprovalId('run-1:exec:0');
    unawaited(sink.register(approval, runId: runA));
    final answer = channel.askApproval(prompt(runA));

    sink.abandon(approval);

    expect(await answer, isFalse);
  });

  test('a prompt with no registration refuses', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(channel.dispose);
    addTearDown(sink.close);

    expect(await channel.askApproval(prompt(runA)), isFalse);
  });

  test('a closed sink refuses without an escaping error', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(channel.dispose);

    sink.close();
    // The stream's done event is delivered asynchronously; wait for the
    // channel to observe it.
    await pumpEventQueue();

    // A `firstWhere` here would throw a StateError, which `decide` does not
    // catch; the listen-based binding refuses quietly instead.
    expect(await channel.askApproval(prompt(runA)), isFalse);
  });

  test('a decision for one run does not answer another', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(channel.dispose);
    addTearDown(sink.close);

    final approval = ApprovalId('run-1:exec:0');
    final registered = sink.register(approval, runId: runA);

    // runB shares runA's prefix but has its own registration-less prompt.
    expect(await channel.askApproval(prompt(runB)), isFalse);

    expect(sink.decide(approval, true), ApprovalDecisionSinkOutcome.applied);
    expect(await registered, isTrue);
  });

  test('a subtask id with a colon is not matched by prefix', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(channel.dispose);
    addTearDown(sink.close);

    final childApproval = ApprovalId('run-1:step:2:exec:0');
    final child = sink.register(childApproval, runId: runB);

    // The parent's prompt must not take the child's registration.
    expect(await channel.askApproval(prompt(runA)), isFalse);

    expect(
      sink.decide(childApproval, true),
      ApprovalDecisionSinkOutcome.applied,
    );
    expect(await child, isTrue);
  });

  test('a second ask in the same run uses a new registration', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(channel.dispose);
    addTearDown(sink.close);

    final firstApproval = ApprovalId('run-1:exec:0');
    unawaited(sink.register(firstApproval, runId: runA));
    final firstAnswer = channel.askApproval(prompt(runA));
    sink.decide(firstApproval, true);
    expect(await firstAnswer, isTrue);

    // Reusing the run id must not hand back the already completed future.
    final secondApproval = ApprovalId('run-1:exec:1');
    final second = sink.register(secondApproval, runId: runA);
    final secondAnswer = channel.askApproval(prompt(runA));
    expect(secondAnswer, isNot(same(firstAnswer)));

    sink.decide(secondApproval, false);
    expect(await second, isFalse);
    expect(await secondAnswer, isFalse);
  });

  test('dispose stops observation and later asks refuse', () async {
    final sink = ApprovalDecisionSink();
    final channel = ApiApprovalChannel(sink);
    addTearDown(sink.close);

    final approval = ApprovalId('run-1:exec:0');
    final registered = sink.register(approval, runId: runA);

    await channel.dispose();

    expect(await channel.askApproval(prompt(runA)), isFalse);
    // The sink's own future is not the channel's to complete; abandon it so
    // the test does not leave a pending ask.
    sink.abandon(approval);
    expect(await registered, isFalse);
  });

  group('ChannelApprovalService over the API channel', () {
    test('no decision ends as timeout, not a hang', () async {
      final sink = ApprovalDecisionSink();
      final channel = ApiApprovalChannel(sink);
      addTearDown(channel.dispose);
      addTearDown(sink.close);

      // The registration never gets a decision; the service's window expires.
      final approval = ApprovalId('run-1:exec:0');
      unawaited(sink.register(approval, runId: runA));

      final service = ChannelApprovalService(
        channel: channel,
        timeout: const Duration(milliseconds: 20),
      );
      final outcome = await service
          .decide(
            fakeRun(id: runA),
            fakeSpec('save', risk: Risk.write),
            const {},
          )
          .timeout(const Duration(seconds: 2));

      expect(outcome, ApprovalOutcome.timeout);
      expect(outcome.journalReason, 'timeout');
    });

    test('a channel over a closed stream refuses, not channelError', () async {
      final sink = ApprovalDecisionSink();
      final channel = ApiApprovalChannel(sink);
      addTearDown(channel.dispose);

      sink.close();
      await pumpEventQueue();

      final service = ChannelApprovalService(
        channel: channel,
        timeout: const Duration(milliseconds: 20),
      );
      final outcome = await service.decide(
        fakeRun(id: runA),
        fakeSpec('save', risk: Risk.write),
        const {},
      );

      expect(outcome, ApprovalOutcome.refused);
      expect(outcome.journalReason, 'refused');
    });
  });
}

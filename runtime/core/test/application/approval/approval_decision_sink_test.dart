// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The shared approval decision sink: the first answer wins within the
/// resolution window, an abandoned ask completes `false`, and an id that ages
/// out of the window is forgotten
/// (docs/adr/0045-api-approval-transport.md).
library;

import 'dart:async';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026);
  late DateTime clock;
  late ApprovalDecisionSink sink;

  final runA = RunId('run-1');
  final runB = RunId('sub:run-1:step:2');

  setUp(() {
    clock = now;
    sink = ApprovalDecisionSink(
      resolutionWindow: const Duration(seconds: 120),
      clock: () => clock,
    );
  });

  test('first answer wins within the resolution window', () async {
    final future = sink.register(ApprovalId('run-1:0'), runId: runA);

    expect(
      sink.decide(ApprovalId('run-1:0'), true),
      ApprovalDecisionSinkOutcome.applied,
    );
    expect(await future, isTrue);

    clock = now.add(const Duration(seconds: 30));
    expect(
      sink.decide(ApprovalId('run-1:0'), false),
      ApprovalDecisionSinkOutcome.alreadyDecided,
    );
  });

  test('an id that ages out of the window is treated as unknown', () async {
    unawaited(sink.register(ApprovalId('run-1:0'), runId: runA));
    sink.decide(ApprovalId('run-1:0'), true);

    clock = now.add(const Duration(seconds: 121));
    expect(
      sink.decide(ApprovalId('run-1:0'), false),
      ApprovalDecisionSinkOutcome.unknown,
    );
  });

  test(
    'an abandoned id completes false, then conflicts within the window',
    () async {
      final future = sink.register(ApprovalId('run-1:0'), runId: runA);
      sink.abandon(ApprovalId('run-1:0'));

      // The ask that still waits must not hang: the abandon is a refusal.
      expect(await future, isFalse);
      expect(
        sink.decide(ApprovalId('run-1:0'), true),
        ApprovalDecisionSinkOutcome.alreadyDecided,
      );

      clock = now.add(const Duration(seconds: 121));
      expect(
        sink.decide(ApprovalId('run-1:0'), true),
        ApprovalDecisionSinkOutcome.unknown,
      );
    },
  );

  test('registering an id again clears a stale decided entry', () async {
    unawaited(sink.register(ApprovalId('run-1:0'), runId: runA));
    expect(
      sink.decide(ApprovalId('run-1:0'), true),
      ApprovalDecisionSinkOutcome.applied,
    );
    expect(
      sink.decide(ApprovalId('run-1:0'), true),
      ApprovalDecisionSinkOutcome.alreadyDecided,
    );

    // A reused id (a resumed run before execution ids were unique) must not be
    // stranded by the window: registering it makes the new request decidable.
    final reused = sink.register(ApprovalId('run-1:0'), runId: runA);
    expect(
      sink.decide(ApprovalId('run-1:0'), false),
      ApprovalDecisionSinkOutcome.applied,
    );
    expect(await reused, isFalse);
  });

  test('an id that was never pending is unknown', () {
    expect(
      sink.decide(ApprovalId('run-1:0'), true),
      ApprovalDecisionSinkOutcome.unknown,
    );
  });

  test('the default window is the task approval timeout', () {
    var later = now;
    final defaultSink = ApprovalDecisionSink(clock: () => later);
    unawaited(defaultSink.register(ApprovalId('run-1:0'), runId: runA));
    defaultSink.decide(ApprovalId('run-1:0'), true);

    // A duplicate decision after the old 60-second window is still a conflict,
    // so a client that retries a task decision gets `alreadyDecided`/409.
    later = now.add(const Duration(seconds: 61));
    expect(
      defaultSink.decide(ApprovalId('run-1:0'), false),
      ApprovalDecisionSinkOutcome.alreadyDecided,
    );

    later = now.add(const Duration(hours: 24, seconds: 1));
    expect(
      defaultSink.decide(ApprovalId('run-1:0'), false),
      ApprovalDecisionSinkOutcome.unknown,
    );
  });

  group('registrations stream', () {
    test('publishes each ask with its run id, in order', () async {
      final events = <ApprovalRegistration>[];
      sink.registrations.listen(events.add);

      final first = sink.register(ApprovalId('run-1:0'), runId: runA);
      final second = sink.register(ApprovalId('run-1:1'), runId: runA);
      final third = sink.register(ApprovalId('run-1:2'), runId: runB);

      // The stream is synchronous, so a listener already saw the registration
      // before `register` returned.
      expect(events, hasLength(3));
      expect(events.map((event) => event.id.value), [
        'run-1:0',
        'run-1:1',
        'run-1:2',
      ]);
      expect(events.map((event) => event.runId), [runA, runA, runB]);
      expect(events[0].decision, same(first));
      expect(events[1].decision, same(second));
      expect(events[2].decision, same(third));
    });
  });

  group('close', () {
    test('completes every pending ask false and refuses later asks', () async {
      final first = sink.register(ApprovalId('run-1:0'), runId: runA);
      final second = sink.register(ApprovalId('run-1:1'), runId: runB);

      sink.close();

      expect(await first, isFalse);
      expect(await second, isFalse);
      // A later ask is already denied and is not published.
      expect(await sink.register(ApprovalId('run-1:2'), runId: runA), isFalse);
    });

    test('closes the registration stream', () async {
      final done = Completer<void>();
      sink.registrations.listen((_) {}, onDone: done.complete);

      sink.close();

      await done.future.timeout(const Duration(seconds: 1));
    });
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The shared approval decision sink: the first answer wins within the
/// resolution window, and an id that ages out of the window is forgotten
/// (docs/plan/M9.md Step 7).
library;

import 'dart:async';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026);
  late DateTime clock;
  late ApprovalDecisionSink sink;

  setUp(() {
    clock = now;
    sink = ApprovalDecisionSink(
      resolutionWindow: const Duration(seconds: 120),
      clock: () => clock,
    );
  });

  test('first answer wins within the resolution window', () async {
    final future = sink.register(ApprovalId('run-1:0'));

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
    unawaited(sink.register(ApprovalId('run-1:0')));
    sink.decide(ApprovalId('run-1:0'), true);

    clock = now.add(const Duration(seconds: 121));
    expect(
      sink.decide(ApprovalId('run-1:0'), false),
      ApprovalDecisionSinkOutcome.unknown,
    );
  });

  test('an abandoned id is a conflict within the window and unknown after', () {
    sink.abandon(ApprovalId('run-1:0'));

    expect(
      sink.decide(ApprovalId('run-1:0'), true),
      ApprovalDecisionSinkOutcome.alreadyDecided,
    );

    clock = now.add(const Duration(seconds: 121));
    expect(
      sink.decide(ApprovalId('run-1:0'), true),
      ApprovalDecisionSinkOutcome.unknown,
    );
  });

  test('registering an id again clears a stale decided entry', () async {
    unawaited(sink.register(ApprovalId('run-1:0')));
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
    final reused = sink.register(ApprovalId('run-1:0'));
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
    unawaited(defaultSink.register(ApprovalId('run-1:0')));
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
}

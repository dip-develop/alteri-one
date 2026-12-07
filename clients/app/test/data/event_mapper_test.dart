// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/event_mapper.dart';
import 'package:alteri_one_app/domain/app_event.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final DateTime at = DateTime.utc(2026, 12, 7);

  test('maps run.started and advances the sequence', () {
    final mapper = AgentEventMapper();
    final AppEvent? mapped = mapper.map(
      RunStarted(at: at, seq: 3, runId: 'run-1', profile: 'assistant'),
    );
    expect(mapped, isA<RunStartedEvent>());
    expect((mapped! as RunStartedEvent).runId, 'run-1');
    expect((mapped as RunStartedEvent).profile, 'assistant');
    expect(mapper.lastSeq, 3);
  });

  test('maps run.finished with its state and result', () {
    final mapper = AgentEventMapper();
    final AppEvent? mapped = mapper.map(
      RunFinished(
        at: at,
        seq: 4,
        runId: 'run-1',
        state: 'completed',
        result: 'done',
      ),
    );
    final RunFinishedEvent event = mapped! as RunFinishedEvent;
    expect(event.state, 'completed');
    expect(event.result, 'done');
    expect(mapper.lastSeq, 4);
  });

  test('maps approval.requested and approval.resolved', () {
    final mapper = AgentEventMapper();
    final AppEvent? requested = mapper.map(
      ApprovalRequested(
        at: at,
        seq: 5,
        approvalId: 'a-1',
        runId: 'run-1',
        tool: 'devd__save',
      ),
    );
    final ApprovalRequestedEvent request = requested! as ApprovalRequestedEvent;
    expect(request.approvalId, 'a-1');
    expect(request.tool, 'devd__save');

    final AppEvent? resolved = mapper.map(
      ApprovalResolved(at: at, seq: 6, approvalId: 'a-1', granted: true),
    );
    final ApprovalResolvedEvent decision = resolved! as ApprovalResolvedEvent;
    expect(decision.granted, isTrue);
    expect(mapper.lastSeq, 6);
  });

  test('maps server.shutdown', () {
    final mapper = AgentEventMapper();
    final AppEvent? mapped = mapper.map(ServerShutdown(at: at));
    expect(mapped, isA<ServerShutdownEvent>());
  });

  test('skips UnknownEvent without failing or advancing the sequence', () {
    final mapper = AgentEventMapper();
    final AppEvent? mapped = mapper.map(UnknownEvent(at: at, type: 'future'));
    expect(mapped, isNull);
    expect(mapper.lastSeq, 0);
  });

  test('a lower sequence never regresses lastSeq', () {
    final mapper = AgentEventMapper();
    mapper.map(RunStarted(at: at, seq: 9, runId: 'run-1', profile: 'p'));
    mapper.map(RunStarted(at: at, seq: 2, runId: 'run-1', profile: 'p'));
    expect(mapper.lastSeq, 9);
  });
}

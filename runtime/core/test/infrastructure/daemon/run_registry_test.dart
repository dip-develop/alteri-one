// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The run registry's pause and resume actions
/// (docs/spec/task-mode.md, section 29.3; docs/plan/M6.md Step 12).
library;

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import '../../application/agent_fakes.dart';

/// A turn in which the model only requests [calls].
Turn _toolTurn(List<ToolCall> calls) =>
    Turn('', Message.assistant('', calls), calls);

/// A turn with a final reply and no tool calls.
Turn _finalTurn(String text) => Turn(text, Message.assistant(text), const []);

/// A well-formed call of the tool [name].
ToolCall _call(String id, String name) =>
    ToolCall.valid(id: id, name: name, input: const {'q': 'x'});

/// Polls [registry] until run [id] reaches [state], or 2 s elapse.
Future<RunView> _awaitState(
  RunRegistry registry,
  String id,
  RunState state,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (DateTime.now().isBefore(deadline)) {
    final view = await registry.getRun(id);
    if (view != null && view.state == state) return view;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return (await registry.getRun(id))!;
}

void main() {
  setUp(applyBlocDefaults);

  Profile profile() => Profile(
    'task',
    'local',
    'task',
    ['ext__echo'],
    Budget(10, 60_000, const Duration(seconds: 30), 2_048),
    const {Risk.read: Decision.allow},
    const {},
  );

  RunRegistry buildRegistry({
    required LlmPort llm,
    required ToolRegistry registry,
    required JournalPort journal,
    required TranscriptPort transcript,
  }) {
    final publisher = StatePublisher.withLimits(capacity: 64);
    final service = RunService(
      deps: AgentDepsFactory(
        llm,
        registry,
        journal,
        PolicyGate(const {Risk.read: Decision.allow}, false),
        FakeApprovals(true),
        const FailClosedAgentConfig(),
        const PromptContextBuilder(),
        transcript,
      ),
      publisher: publisher,
      approvalsBloc: ApprovalsBloc(),
    );
    return RunRegistry(service: service, journal: journal, publisher: publisher)
      ..profile = profile();
  }

  group('RunRegistry pause and resume', () {
    test('pauseRun drives the run to paused and resumeRun continues it', () async {
      final journal = FakeJournal();
      final transcript = FakeTranscriptStore();
      final llm = FakeLlm((call, messages) {
        if (call == 0) return _toolTurn([_call('c1', 'ext__echo')]);
        return _finalTurn('done');
      });
      late RunRegistry registry;
      // The tool requests the pause as it runs, so the loop finishes this step
      // and then stops at the next step boundary (section 29.3).
      final tool = FakeTool(
        fakeSpec('echo'),
        output: 'ok',
        onCall: () => unawaited(registry.pauseRun('run-0')),
      );
      registry = buildRegistry(
        llm: llm,
        registry: FakeRegistry((_) => ToolSet([tool])),
        journal: journal,
        transcript: transcript,
      );

      final created = await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      expect(created.id, 'run-0');

      final paused = await _awaitState(registry, 'run-0', RunState.paused);
      expect(paused.state, RunState.paused);
      // The step that was running when the pause arrived completed: the tool
      // ran exactly once.
      expect(tool.calls, 1);

      // Pausing an already paused run is a conflict, not a second pause.
      expect(await registry.pauseRun('run-0'), isA<RunActionConflict>());

      final resumed = await registry.resumeRun('run-0');
      expect(resumed, isA<RunActionApplied>());

      final completed = await _awaitState(
        registry,
        'run-0',
        RunState.completed,
      );
      expect(completed.state, RunState.completed);
      // The resumed loop continued from the last completed step: the tool did
      // not run again.
      expect(tool.calls, 1);
    });

    test('resumeRun on a run that is not paused is a conflict', () async {
      final registry = buildRegistry(
        llm: FakeLlm((call, messages) => _finalTurn('ok')),
        registry: FakeRegistry((_) => ToolSet(const [])),
        journal: FakeJournal(),
        transcript: FakeTranscriptStore(),
      );
      await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(await registry.resumeRun('run-0'), isA<RunActionConflict>());
      expect(await registry.pauseRun('run-0'), isA<RunActionConflict>());
      expect(await registry.resumeRun('missing'), isA<RunActionNotFound>());
      expect(await registry.pauseRun('missing'), isA<RunActionNotFound>());
    });
  });
}

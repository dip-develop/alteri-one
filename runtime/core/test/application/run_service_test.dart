// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The application service that binds `runAgent` to `RunBloc` and publishes
/// `AgentEvent`s (docs/spec/domain.md, sections 8.10 and 8.11).
library;

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import 'agent_fakes.dart';

/// A [RunBloc] that counts how often [close] was called.
final class CountingRunBloc extends RunBloc {
  /// Creates the bloc for [runId].
  new({required super.runId});

  /// Number of [close] calls.
  int closeCount = 0;

  @override
  Future<void> close() async {
    closeCount++;
    await super.close();
  }
}

/// A [RunBloc] that records the errors its event handlers raise.
final class RecordingRunBloc extends RunBloc {
  /// Creates the bloc for [runId].
  new({required super.runId});

  /// The errors reported to [onError], in order.
  final List<Object> errors = <Object>[];

  @override
  void onError(Object error, StackTrace stackTrace) {
    errors.add(error);
    super.onError(error, stackTrace);
  }
}

/// A turn in which the model only requests [calls].
Turn _toolTurn(List<ToolCall> calls) =>
    Turn('', Message.assistant('', calls), calls);

/// A turn with a final reply and no tool calls.
Turn _finalTurn(String text) => Turn(text, Message.assistant(text), const []);

/// A well-formed call of the tool [name].
ToolCall _call(String id, String name) =>
    ToolCall.valid(id: id, name: name, input: const {'q': 'x'});

/// Lets the publisher's stream controller deliver queued events.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// An [ApprovalChannel] that plays [answers] in order.
///
/// A `null` entry never answers, so the service's own timeout fires; a `bool`
/// entry answers immediately. A test uses this to time out one ask and then let
/// a later ask prompt normally.
final class _ScriptedApprovalChannel implements ApprovalChannel {
  /// Creates the channel over the per-ask [answers].
  new(this.answers);

  /// The answer of each ask, in order; `null` means no answer.
  final List<bool?> answers;

  /// Number of asks reached.
  int asks = 0;

  @override
  Future<bool> askApproval(ApprovalPrompt prompt) {
    final index = asks++;
    final answer = index < answers.length ? answers[index] : null;
    if (answer == null) return Completer<bool>().future;
    return Future.value(answer);
  }
}

void main() {
  setUp(applyBlocDefaults);

  group('RunService', () {
    late StatePublisher publisher;
    late List<AgentEvent> runs;
    late List<AgentEvent> approvals;
    late ApprovalsBloc approvalsBloc;
    late ApprovalDecisionSink decisionSink;

    setUp(() {
      approvalsBloc = ApprovalsBloc();
      decisionSink = ApprovalDecisionSink();
      publisher = StatePublisher.withLimits(capacity: 64);
      runs = <AgentEvent>[];
      approvals = <AgentEvent>[];
      // Subscribed before `run`, so nothing published during the run is lost.
      publisher.subscribe(StateTopic.runs).listen(runs.add);
      publisher.subscribe(StateTopic.approvals).listen(approvals.add);
    });

    RunService service({
      required AgentDepsFactory deps,
      required RunBloc Function(RunId) factory,
    }) => RunService(
      deps: deps,
      publisher: publisher,
      approvalsBloc: approvalsBloc,
      decisionSink: decisionSink,
      blocFactory: factory,
    );

    AgentDepsFactory factory({
      required LlmPort llm,
      JournalPort? journal,
      ToolRegistry? registry,
      PolicyGate? policy,
      ApprovalService? approval,
      TranscriptPort? transcript,
      int? contextWindowTokens,
    }) => AgentDepsFactory(
      llm,
      registry ?? FakeRegistry((_) => ToolSet(const [])),
      journal ?? FakeJournal(),
      policy ?? PolicyGate(const {}, false),
      approval ?? FakeApprovals(false),
      const FailClosedAgentConfig(),
      const PromptContextBuilder(),
      transcript,
      contextWindowTokens: contextWindowTokens,
    );

    test('binds a completed run to RunBloc and publishes run.started and '
        'run.finished', () async {
      late RunBloc bloc;
      final llm = FakeLlm((call, messages) => _finalTurn('all done'));

      final result = await service(
        deps: factory(llm: llm),
        factory: (id) => bloc = RunBloc(runId: id),
      ).run(fakeRun());
      await _settle();

      expect(result, isA<RunCompleted>());
      expect(bloc.state.runId, RunId('run-1'));
      expect(bloc.state.runState, RunState.completed);
      expect(runs, hasLength(2));
      expect(runs.first, isA<RunStarted>());
      expect(
        runs.last,
        isA<RunFinished>().having(
          (e) => e.state,
          'state',
          RunState.completed.name,
        ),
      );
      final finished = runs.last as RunFinished;
      expect(finished.result, 'all done');
      expect(finished.runId, 'run-1');
    });

    test('records the transcript through the run', () async {
      final transcript = FakeTranscriptStore();
      final tool = FakeTool(fakeSpec('echo'), output: 'tool-out');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__echo')]);
        }
        return _finalTurn('done');
      });

      await service(
        deps: factory(
          llm: llm,
          transcript: transcript,
          registry: FakeRegistry((_) => ToolSet([tool])),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun());
      await _settle();

      final entries = transcript.entriesFor(RunId('run-1'));
      // One assistant turn with the tool call, one tool-results message, and
      // the final assistant turn.
      expect(entries, hasLength(3));
      expect(entries.first.message.role, MessageRole.assistant);
      expect(entries[1].message.role, MessageRole.tool);
      expect(entries.last.message.text, 'done');
    });

    test('publishes run.started with the profile', () async {
      final llm = FakeLlm((call, messages) => _finalTurn('ok'));

      await service(
        deps: factory(llm: llm),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(profile: 'chat'));
      await _settle();

      final started = runs.first as RunStarted;
      expect(started.profile, 'chat');
      expect(started.runId, 'run-1');
    });

    test('projects the journal steps into RunStepDoneEvent', () async {
      late RunBloc bloc;
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('echo'), output: 'done');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__echo')]);
        }
        return _finalTurn('finished');
      });

      await service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.read: Decision.allow}, false),
        ),
        factory: (id) => bloc = RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__echo'}));

      // A tool round-trip and the final turn: two succeeded model calls.
      expect(bloc.state.steps, 2);
      expect(bloc.state.runState, RunState.completed);
      final calls = await journal.modelCallsForRun(RunId('run-1'));
      expect(calls, hasLength(2));
      expect(
        calls.every((c) => c.status == InvocationStatus.succeeded),
        isTrue,
      );
    });

    test('settles the bloc before returning', () async {
      late RunBloc bloc;
      final llm = FakeLlm((call, messages) => _finalTurn('ok'));
      final states = <RunState>[];

      await service(
        deps: factory(llm: llm),
        factory: (id) =>
            bloc = RunBloc(runId: id)
              ..stream.listen((s) => states.add(s.runState)),
      ).run(fakeRun());

      expect(states.last, RunState.completed);
      expect(bloc.state.runState, RunState.completed);
      // The bloc is closed by the service, so no further state can arrive.
      expect(bloc.isClosed, isTrue);
    });

    test('maps budget exhaustion to RunBudgetExceededEvent and '
        'run.finished(budgetExceeded)', () async {
      late RunBloc bloc;
      final tool = FakeTool(fakeSpec('a'), output: 'done');
      final llm = FakeLlm(
        (call, messages) => _toolTurn([_call('c$call', 'ext__a')]),
      );

      final result = await service(
        deps: factory(
          llm: llm,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.read: Decision.allow}, false),
        ),
        factory: (id) => bloc = RunBloc(runId: id),
      ).run(fakeRun(maxSteps: 2, tools: {'ext__a'}));
      await _settle();

      expect(result, isA<RunBudgetExceeded>());
      expect(bloc.state.runState, RunState.budgetExceeded);
      final finished = runs.last as RunFinished;
      expect(finished.state, RunState.budgetExceeded.name);
      expect(finished.result, isNull);
      // Two steps were projected: one per succeeded model call.
      expect(bloc.state.steps, 2);
    });

    test(
      'publishes approval.requested and approval.resolved(granted: true)',
      () async {
        final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
        final llm = FakeLlm((call, messages) {
          if (call == 0) {
            return _toolTurn([_call('c1', 'ext__save')]);
          }
          return _finalTurn('saved');
        });

        await service(
          deps: factory(
            llm: llm,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: FakeApprovals(true),
          ),
          factory: (id) => RunBloc(runId: id),
        ).run(fakeRun(tools: {'ext__save'}));
        await _settle();

        expect(approvals, hasLength(2));
        final requested = approvals.first as ApprovalRequested;
        expect(requested.runId, 'run-1');
        expect(requested.tool, 'ext__save');
        expect(
          requested.approvalId,
          matches(RegExp(r'^run-1:[0-9a-f]{16}:\d+$')),
        );
        final resolved = approvals.last as ApprovalResolved;
        expect(resolved.approvalId, requested.approvalId);
        expect(resolved.granted, isTrue);
        expect(tool.calls, 1);
      },
    );

    test('each execution gets a different random approval token', () async {
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      Future<void> execute() => service(
        deps: factory(
          // A fresh model per execution, so each starts at the tool turn.
          llm: FakeLlm((call, messages) {
            if (call == 0) return _toolTurn([_call('c1', 'ext__save')]);
            return _finalTurn('saved');
          }),
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: FakeApprovals(true),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__save'}));

      await execute();
      await execute();
      await _settle();

      final ids = approvals
          .whereType<ApprovalRequested>()
          .map((event) => event.approvalId)
          .toList();
      expect(ids, hasLength(2));
      // `run-1:<16 hex token>:<counter>`: the counter is per execution and may
      // repeat, so the random token is what keeps the two ids apart.
      final tokens = ids.map((id) => id.split(':')[1]).toSet();
      expect(tokens, hasLength(2));
      expect(
        tokens.every((token) => RegExp(r'^[0-9a-f]{16}$').hasMatch(token)),
        isTrue,
      );
    });

    test(
      'publishes approval.resolved(granted: false) and the run continues',
      () async {
        final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
        final llm = FakeLlm((call, messages) {
          if (call == 0) {
            return _toolTurn([_call('c1', 'ext__save')]);
          }
          return _finalTurn('nothing saved');
        });

        final result = await service(
          deps: factory(
            llm: llm,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: FakeApprovals(false),
          ),
          factory: (id) => RunBloc(runId: id),
        ).run(fakeRun(tools: {'ext__save'}));
        await _settle();

        expect(approvals, hasLength(2));
        expect((approvals.last as ApprovalResolved).granted, isFalse);
        expect(tool.calls, 0);
        expect(
          llm.requests[1].last.toolResults.single.errorCode,
          'not_approved',
        );
        expect(result, isA<RunCompleted>());
      },
    );

    test('returns the run to running when the approval service throws', () async {
      late RunBloc bloc;
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('never');
      });
      final failure = StateError('channel down');

      await expectLater(
        service(
          deps: factory(
            llm: llm,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: FakeApprovals(false, error: failure),
          ),
          factory: (id) => bloc = RunBloc(runId: id),
        ).run(fakeRun(tools: {'ext__save'})),
        throwsA(same(failure)),
      );
      await _settle();

      // The denied decision moved the bloc out of `waitingApproval` before the
      // failure, so `RunFailedEvent` was a valid transition.
      expect(bloc.state.runState, RunState.failed);
      final finished = runs.last as RunFinished;
      expect(finished.state, RunState.failed.name);
      final resolved = approvals.last as ApprovalResolved;
      expect(resolved.granted, isFalse);
      expect(tool.calls, 0);
    });

    test('never queues a second denial when the approval service throws', () async {
      late RecordingRunBloc bloc;
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('never');
      });

      await expectLater(
        service(
          deps: factory(
            llm: llm,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: FakeApprovals(false, error: StateError('channel down')),
          ),
          factory: (id) => bloc = RecordingRunBloc(runId: id),
        ).run(fakeRun(tools: {'ext__save'})),
        throwsA(isA<StateError>()),
      );
      await _settle();

      // Exactly one denial: the bridge's, which returned the bloc to `running`
      // before the failure. A second denial from the service would be
      // `running + approvalDenied`, an `InvalidTransition` the recording bloc
      // would surface through `onError`.
      expect(bloc.errors, isEmpty);
      expect(bloc.state.runState, RunState.failed);
      expect(bloc.state.pendingApproval, isNull);
      expect(approvals, hasLength(2));
      expect((approvals.last as ApprovalResolved).granted, isFalse);
    });

    test('a refusal is journalled and the run continues', () async {
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('nothing saved');
      });

      final result = await service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: FakeApprovals(false),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__save'}));
      await _settle();

      expect(result, isA<RunCompleted>());
      // The request reached the journal before the owner was asked.
      expect(journal.approvalRecords, hasLength(1));
      expect(
        journal.approvalRecords.single,
        matches(
          RegExp(r'^approvalRequested run-1:[0-9a-f]{16}:\d+ ext__save$'),
        ),
      );
      final record = (await journal.approvalsForRun(RunId('run-1'))).single;
      expect(record.granted, isFalse);
      expect(record.reason, 'refused');
      expect(record.decidedAt, isNotNull);
    });

    test('a task approval timeout pauses the run and is journalled', () async {
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('nothing saved');
      });
      late RunBloc bloc;
      final pause = PauseSignal();
      // The channel-backed service times out when no answer arrives.
      final serviceWithChannel = RunService(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: ChannelApprovalService(
            channel: FakeApprovalChannel(true, never: true),
            timeout: const Duration(milliseconds: 20),
          ),
        ),
        publisher: publisher,
        approvalsBloc: approvalsBloc,
        decisionSink: decisionSink,
        blocFactory: (id) => bloc = RunBloc(runId: id),
      );

      final result = await serviceWithChannel.run(
        fakeRun(tools: {'ext__save'}),
        pause: pause,
      );
      await _settle();

      // The timeout is a refusal of the step and a pause of the run: the loop
      // stops at the next step boundary instead of continuing without the
      // approved write (docs/spec/domain.md, section 8.8).
      expect(result, isA<RunPaused>());
      expect(bloc.state.runState, RunState.paused);
      expect(pause.isPaused, isTrue);
      final records = await journal.approvalsForRun(RunId('run-1'));
      expect(records, hasLength(1));
      // A refusal with no answer: the tool never ran.
      expect(records.single.granted, isFalse);
      expect(tool.calls, 0);
      expect(journal.approvalResolutions, hasLength(1));
      // The channel-backed service reports the reason, so the audit record
      // tells a timeout apart from an owner who refused.
      expect(records.single.reason, 'timeout');
      expect(journal.approvalResolutions, hasLength(1));
      expect(
        journal.approvalResolutions.single,
        matches(RegExp(r'^approvalResolved run-1:[0-9a-f]{16}:\d+ timeout$')),
      );
      // A pause is not terminal: no `run.finished` is published.
      expect(runs.whereType<RunFinished>(), isEmpty);
    });

    test(
      'a chat approval timeout is a refusal and the run continues',
      () async {
        final journal = FakeJournal();
        final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
        final llm = FakeLlm((call, messages) {
          if (call == 0) {
            return _toolTurn([_call('c1', 'ext__save')]);
          }
          return _finalTurn('nothing saved');
        });
        late RunBloc bloc;
        // The registry hands every run a pause signal; a chat timeout must not
        // use it (docs/spec/domain.md, section 8.8).
        final pause = PauseSignal();

        final result =
            await service(
              deps: factory(
                llm: llm,
                journal: journal,
                registry: FakeRegistry((_) => ToolSet([tool])),
                policy: PolicyGate(const {Risk.write: Decision.ask}, true),
                approval: ChannelApprovalService(
                  channel: FakeApprovalChannel(true, never: true),
                  timeout: const Duration(milliseconds: 20),
                ),
              ),
              factory: (id) => bloc = RunBloc(runId: id),
            ).run(
              fakeRun(mode: RunMode.chat, tools: {'ext__save'}),
              pause: pause,
            );
        await _settle();

        expect(result, isA<RunCompleted>());
        expect(bloc.state.runState, RunState.completed);
        expect(pause.isPaused, isFalse);
        expect(tool.calls, 0);
        final record = (await journal.approvalsForRun(RunId('run-1'))).single;
        expect(record.granted, isFalse);
        expect(record.reason, 'timeout');
      },
    );

    test(
      'a chat timeout denies only its ask and a later ask still prompts',
      () async {
        final journal = FakeJournal();
        final first = FakeTool(fakeSpec('a', risk: Risk.write), output: 'a');
        final second = FakeTool(fakeSpec('b', risk: Risk.write), output: 'b');
        // The first ask times out; the queued second ask must still prompt and
        // be approved (the timeout must not latch for a chat run).
        final channel = _ScriptedApprovalChannel([null, true]);
        final llm = FakeLlm((call, messages) {
          if (call == 0) {
            return _toolTurn([_call('c1', 'ext__a'), _call('c2', 'ext__b')]);
          }
          return _finalTurn('done');
        });

        final result = await service(
          deps: factory(
            llm: llm,
            journal: journal,
            registry: FakeRegistry((_) => ToolSet([first, second])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: ChannelApprovalService(
              channel: channel,
              timeout: const Duration(milliseconds: 20),
            ),
          ),
          factory: (id) => RunBloc(runId: id),
        ).run(fakeRun(mode: RunMode.chat, tools: {'ext__a', 'ext__b'}));
        await _settle();

        expect(result, isA<RunCompleted>());
        // Both asks reached the channel: the first timeout did not deny the
        // second on entry. Only the timed-out call was refused.
        expect(channel.asks, 2);
        expect(first.calls, 0);
        expect(second.calls, 1);
        final records = await journal.approvalsForRun(RunId('run-1'));
        expect(records, hasLength(2));
        expect(
          records.where((record) => record.reason == 'timeout'),
          hasLength(1),
        );
        expect(
          records.where((record) => record.granted ?? false),
          hasLength(1),
        );
      },
    );

    test('a subtask approval timeout does not pause the parent', () async {
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([
            ToolCall.valid(
              id: 'p0',
              name: 'task__spawn',
              input: const {
                'goal': 'sub',
                'tools': ['ext__save'],
              },
            ),
          ]);
        }
        // The subtask asks for the write, is refused on timeout, and finishes.
        if (call == 1) return _toolTurn([_call('c1', 'ext__save')]);
        if (call == 2) return _finalTurn('sub done');
        return _finalTurn('parent done');
      });
      late RunBloc bloc;
      final pause = PauseSignal();

      final result =
          await service(
            deps: factory(
              llm: llm,
              journal: journal,
              registry: FakeRegistry((_) => ToolSet([tool])),
              policy: PolicyGate(const {
                Risk.read: Decision.allow,
                Risk.write: Decision.ask,
              }, true),
              approval: ChannelApprovalService(
                channel: FakeApprovalChannel(true, never: true),
                timeout: const Duration(milliseconds: 20),
              ),
            ),
            factory: (id) => bloc = RunBloc(runId: id),
          ).run(
            fakeRun(
              tools: {'ext__save', 'task__spawn'},
              // The default subtask share is 50 steps, so the parent must have more
              // to keep stepping after the reservation.
              budget: Budget(200, 60_000, const Duration(hours: 8), 2_048),
            ),
            pause: pause,
          );
      await _settle();

      // A subtask shares the parent's pause signal but its timeout is a refusal
      // that lets the parent continue, never a request for that signal.
      expect(result, isA<RunCompleted>());
      expect(bloc.state.runState, RunState.completed);
      expect(pause.isPaused, isFalse);
      // The timed-out write never ran; the parent still finished.
      expect(tool.calls, 0);
      expect(journal.approvalResolutions, hasLength(1));
      expect(
        journal.approvalResolutions.single,
        matches(RegExp(r'^approvalResolved run-1:[0-9a-f]{16}:\d+ timeout$')),
      );
    });

    test('pausing the parent stops a running subtask', () async {
      final pause = PauseSignal();
      // The subtask's own tool requests the pause while the subtask is running.
      final subTool = FakeTool(
        fakeSpec('sub_work'),
        output: 'sub-out',
        onCall: pause.request,
      );
      final llm = FakeLlm((call, messages) {
        // Parent step 0: spawn a subtask that uses `sub_work`.
        if (call == 0) {
          return _toolTurn([
            ToolCall.valid(
              id: 'p0',
              name: 'task__spawn',
              input: const {
                'goal': 'sub',
                'tools': ['ext__sub_work'],
              },
            ),
          ]);
        }
        // Subtask step 0: call the tool once, which requests the pause.
        if (call == 1) return _toolTurn([_call('c1', 'ext__sub_work')]);
        // Neither the subtask nor the parent may start another step.
        return _finalTurn('should not run');
      });
      late RunBloc bloc;

      final result =
          await service(
            deps: factory(
              llm: llm,
              registry: FakeRegistry((_) => ToolSet([subTool])),
              policy: PolicyGate(const {Risk.read: Decision.allow}, false),
            ),
            factory: (id) => bloc = RunBloc(runId: id),
          ).run(
            fakeRun(
              tools: {'ext__sub_work', 'task__spawn'},
              // The default subtask share is 50 steps; leave the parent enough that
              // only the pause, not a budget, stops it.
              budget: Budget(200, 60_000, const Duration(hours: 8), 2_048),
            ),
            pause: pause,
          );
      await _settle();

      // The pause reached the running subtask: it stopped at its next step
      // boundary (no third model call) and the parent settled `paused`.
      expect(llm.requests, hasLength(2));
      expect(subTool.calls, 1);
      expect(result, isA<RunPaused>());
      expect(bloc.state.runState, RunState.paused);
      expect(pause.isPaused, isTrue);
      expect(runs.whereType<RunFinished>(), isEmpty);
    });

    test(
      'a subtask timeout does not deny the parent\'s later approval',
      () async {
        final journal = FakeJournal();
        final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
        // The subtask's write ask times out; the parent's later write ask must
        // still prompt and be approved (the subtask timeout must not poison the
        // parent's timeout state).
        final channel = _ScriptedApprovalChannel([null, true]);
        final llm = FakeLlm((call, messages) {
          if (call == 0) {
            return _toolTurn([
              ToolCall.valid(
                id: 'p0',
                name: 'task__spawn',
                input: const {
                  'goal': 'sub',
                  'tools': ['ext__save'],
                },
              ),
            ]);
          }
          // The subtask asks for the write and is refused on timeout.
          if (call == 1) return _toolTurn([_call('c1', 'ext__save')]);
          if (call == 2) return _finalTurn('sub done');
          // The parent asks for its own write; it must still prompt.
          if (call == 3) return _toolTurn([_call('c3', 'ext__save')]);
          return _finalTurn('parent done');
        });
        late RunBloc bloc;
        final pause = PauseSignal();

        final result =
            await service(
              deps: factory(
                llm: llm,
                journal: journal,
                registry: FakeRegistry((_) => ToolSet([tool])),
                policy: PolicyGate(const {
                  Risk.read: Decision.allow,
                  Risk.write: Decision.ask,
                }, true),
                approval: ChannelApprovalService(
                  channel: channel,
                  timeout: const Duration(milliseconds: 20),
                ),
              ),
              factory: (id) => bloc = RunBloc(runId: id),
            ).run(
              fakeRun(
                tools: {'ext__save', 'task__spawn'},
                budget: Budget(200, 60_000, const Duration(hours: 8), 2_048),
              ),
              pause: pause,
            );
        await _settle();

        expect(result, isA<RunCompleted>());
        expect(bloc.state.runState, RunState.completed);
        expect(pause.isPaused, isFalse);
        // Two asks reached the channel: the subtask's timeout did not deny the
        // parent's later approval on entry.
        expect(channel.asks, 2);
        // Only the parent's write ran; the subtask's timed-out write did not.
        expect(tool.calls, 1);
        final records = await journal.approvalsForRun(RunId('run-1'));
        expect(records, hasLength(2));
        expect(
          records.where((record) => record.reason == 'timeout'),
          hasLength(1),
        );
        expect(
          records.where((record) => record.granted ?? false),
          hasLength(1),
        );
      },
    );

    test('a channel error is journalled with reason channel_error', () async {
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('nothing saved');
      });

      await service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: ChannelApprovalService(
            channel: FakeApprovalChannel(false, error: Exception('stdin gone')),
          ),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__save'}));
      await _settle();

      final record = (await journal.approvalsForRun(RunId('run-1'))).single;
      expect(record.granted, isFalse);
      expect(record.reason, 'channel_error');
      expect(tool.calls, 0);
    });

    test('a plain ApprovalService that refuses is journalled as refused', () async {
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('nothing saved');
      });

      await service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          // A boolean-only service: it cannot tell a refusal from a timeout, so
          // the bridge records the only reason the interface has.
          approval: const DenyAllApprovals(),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__save'}));
      await _settle();

      final record = (await journal.approvalsForRun(RunId('run-1'))).single;
      expect(record.granted, isFalse);
      expect(record.reason, 'refused');
      expect(tool.calls, 0);
    });

    test('a decision through the sink grants the tool while the channel waits', () async {
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('saved');
      });
      // The interactive channel never answers, so only the sink can resume the
      // run: this is the path the HTTP `POST /v1/approvals/{id}` route drives.
      final channel = FakeApprovalChannel(true, never: true);

      final future = service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: ChannelApprovalService(channel: channel),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__save'}));
      await _settle();

      // The request is now outstanding and the run is blocked on it.
      expect(channel.asks, 1);
      expect(approvalsBloc.state.pending, hasLength(1));
      final pendingId = approvalsBloc.state.pending.keys.first;

      // Deliver the owner's answer the way the API resource does.
      final outcome = decisionSink.decide(pendingId, true);
      expect(outcome, ApprovalDecisionSinkOutcome.applied);

      final result = await future;
      await _settle();

      expect(result, isA<RunCompleted>());
      // The tool the owner approved actually ran.
      expect(tool.calls, 1);
      final record = (await journal.approvalsForRun(RunId('run-1'))).single;
      expect(record.granted, isTrue);
      expect(record.reason, 'granted');
      // The bloc projection was cleared by the decision.
      expect(approvalsBloc.state.pending, isEmpty);
    });

    test('serializes two approvals of one turn', () async {
      late RecordingRunBloc bloc;
      final journal = FakeJournal();
      final first = FakeTool(fakeSpec('a', risk: Risk.write), output: 'a');
      final second = FakeTool(fakeSpec('b', risk: Risk.write), output: 'b');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__a'), _call('c2', 'ext__b')]);
        }
        return _finalTurn('done');
      });

      await service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([first, second])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: FakeApprovals(true),
        ),
        factory: (id) => bloc = RecordingRunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__a', 'ext__b'}));
      await _settle();

      // Two approvals, one after the other, and no invalid transition: the
      // second request was written only after the first was resolved.
      expect(journal.approvalRecords, hasLength(2));
      expect(journal.approvalResolutions, hasLength(2));
      expect(bloc.errors, isEmpty);
      expect(bloc.state.runState, RunState.completed);
      expect(first.calls, 1);
      expect(second.calls, 1);
    });

    test('a multi-call timeout pauses once and denies the remaining asks', () async {
      final journal = FakeJournal();
      final first = FakeTool(fakeSpec('a', risk: Risk.write), output: 'a');
      final second = FakeTool(fakeSpec('b', risk: Risk.write), output: 'b');
      // The first ask times out; the queued second ask must not start its own
      // timeout wait.
      final channel = FakeApprovalChannel(true, never: true);
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__a'), _call('c2', 'ext__b')]);
        }
        return _finalTurn('done');
      });
      final pause = PauseSignal();

      final result = await service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([first, second])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: ChannelApprovalService(
            channel: channel,
            timeout: const Duration(milliseconds: 40),
          ),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__a', 'ext__b'}), pause: pause);
      await _settle();

      expect(result, isA<RunPaused>());
      expect(pause.isPaused, isTrue);
      // Only the first ask reached the channel. The second was denied on entry
      // after the timeout, so the step waited one timeout, not two.
      expect(channel.asks, 1);
      expect(first.calls, 0);
      expect(second.calls, 0);
      expect(journal.approvalRecords, hasLength(1));
      // The entry check (`_timedOut`) denies the queued second ask before it
      // journals or publishes, so only one request ever existed. The serial
      // queue already keeps at most one ask in flight; this proves the entry
      // check is sufficient without a second, in-flight request to cancel.
      expect(approvals.whereType<ApprovalRequested>(), hasLength(1));
    });

    test(
      'a resumed task can decide its new approval through the sink',
      () async {
        final journal = FakeJournal();
        final transcript = FakeTranscriptStore();
        final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
        final llm = FakeLlm((call, messages) {
          if (call <= 1) {
            return _toolTurn([_call('c${call + 1}', 'ext__save')]);
          }
          return _finalTurn('saved');
        });
        final run = fakeRun(tools: {'ext__save'});
        // The first execution gets a short window so the test pauses quickly.
        // The resume gets a realistic window: the poll below must find the new
        // pending request and decide it well inside the channel timeout, so it
        // does not depend on scheduler timing.
        final firstSvc = service(
          deps: factory(
            llm: llm,
            journal: journal,
            transcript: transcript,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: ChannelApprovalService(
              channel: FakeApprovalChannel(true, never: true),
              timeout: const Duration(milliseconds: 40),
            ),
          ),
          factory: (id) => RunBloc(runId: id),
        );
        final resumeSvc = service(
          deps: factory(
            llm: llm,
            journal: journal,
            transcript: transcript,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: ChannelApprovalService(
              channel: FakeApprovalChannel(true, never: true),
              timeout: const Duration(seconds: 5),
            ),
          ),
          factory: (id) => RunBloc(runId: id),
        );

        // First execution: the approval times out and the task pauses.
        final paused = await firstSvc.run(run, pause: PauseSignal());
        expect(paused, isA<RunPaused>());
        expect(tool.calls, 0);
        final firstId = (await journal.approvalsForRun(run.id)).single.id;

        // Second execution (resume): a fresh approval is requested. It must not
        // collide with the first execution's id, and the sink must deliver the
        // owner's decision to the new request.
        final resumedFuture = resumeSvc.resume(run, pause: PauseSignal());
        String? pendingId;
        for (var i = 0; i < 400 && pendingId == null; i++) {
          final pending = approvalsBloc.state.pending;
          if (pending.isNotEmpty) pendingId = pending.keys.first.value;
          if (pendingId == null) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        }
        expect(pendingId, isNotNull);
        expect(pendingId, isNot(firstId.value));

        expect(
          decisionSink.decide(ApprovalId(pendingId!), true),
          ApprovalDecisionSinkOutcome.applied,
        );

        final resumed = await resumedFuture;
        await _settle();
        expect(resumed, isA<RunCompleted>());
        expect(tool.calls, 1);

        // Both journal records survive: the new id does not overwrite the old.
        final all = await journal.approvalsForRun(run.id);
        expect(all, hasLength(2));
        expect(all.map((record) => record.id.value).toSet(), hasLength(2));
      },
    );

    test('the journalled approval deadline is the per-mode deadline', () async {
      Future<ApprovalRecord> recordFor(RunMode mode) async {
        // A wall-clock journal, so `deadline - requestedAt` is the configured
        // window rather than the difference between a fixed stamp and now.
        final journal = FakeJournal(null, DateTime.now);
        final tool = FakeTool(fakeSpec('save', risk: Risk.write));
        final llm = FakeLlm((call, messages) {
          if (call == 0) return _toolTurn([_call('c1', 'ext__save')]);
          return _finalTurn('done');
        });

        await service(
          deps: factory(
            llm: llm,
            journal: journal,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.write: Decision.ask}, true),
            approval: FakeApprovals(false),
          ),
          factory: (id) => RunBloc(runId: id),
        ).run(fakeRun(tools: {'ext__save'}, mode: mode));
        await _settle();
        return (await journal.approvalsForRun(RunId('run-1'))).single;
      }

      final task = await recordFor(RunMode.task);
      final taskWindow = task.deadline.difference(task.requestedAt);
      expect(taskWindow, greaterThan(const Duration(hours: 23)));
      expect(taskWindow, lessThanOrEqualTo(const Duration(hours: 24)));

      final chat = await recordFor(RunMode.chat);
      final chatWindow = chat.deadline.difference(chat.requestedAt);
      expect(chatWindow, greaterThan(const Duration(seconds: 58)));
      expect(chatWindow, lessThanOrEqualTo(const Duration(seconds: 60)));
    });

    test('mirrors approvals into ApprovalsBloc', () async {
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('saved');
      });

      await service(
        deps: factory(
          llm: llm,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: FakeApprovals(true),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__save'}));
      await _settle();

      // The request entered the queue and the decision removed it: nothing is
      // left pending.
      expect(approvalsBloc.state.pending, isEmpty);
    });

    test('a cancelled approval is journalled', () async {
      final journal = FakeJournal();
      final cancel = CancelToken();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('never');
      });

      await expectLater(
        service(
              deps: factory(
                llm: llm,
                journal: journal,
                registry: FakeRegistry((_) => ToolSet([tool])),
                policy: PolicyGate(const {Risk.write: Decision.ask}, true),
                approval: FakeApprovals(
                  true,
                  never: true,
                  onAsk: cancel.cancel,
                ),
              ),
              factory: (id) => RunBloc(runId: id),
            )
            .run(fakeRun(tools: {'ext__save'}, cancel: cancel))
            .timeout(const Duration(seconds: 2)),
        throwsA(isA<RunCancelledException>()),
      );
      await _settle();

      final record = (await journal.approvalsForRun(RunId('run-1'))).single;
      expect(record.granted, isFalse);
      // The exact reason, not just "some reason": the audit record must tell a
      // cancelled approval apart from a refusal or a timeout.
      expect(record.reason, 'cancelled');
    });

    test('maps cancellation to RunCancelledEvent and rethrows', () async {
      late RunBloc bloc;
      final cancel = CancelToken()..cancel();
      final llm = FakeLlm((call, messages) => _finalTurn('never'));

      await expectLater(
        service(
          deps: factory(llm: llm),
          factory: (id) => bloc = RunBloc(runId: id),
        ).run(fakeRun(cancel: cancel)),
        throwsA(isA<RunCancelledException>()),
      );
      await _settle();

      expect(bloc.state.runState, RunState.cancelled);
      expect((runs.last as RunFinished).state, RunState.cancelled.name);
      expect(llm.requests, isEmpty);
    });

    test('a cancel racing the approval answer journals cancelled, not granted', () async {
      final journal = FakeJournal();
      final cancel = CancelToken();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('never');
      });

      // The owner answers `true`, but the run is cancelled in the same window:
      // a grant journalled for a call that never runs would be a false audit
      // record. The cancellation path must win.
      await expectLater(
        service(
              deps: factory(
                llm: llm,
                journal: journal,
                registry: FakeRegistry((_) => ToolSet([tool])),
                policy: PolicyGate(const {Risk.write: Decision.ask}, true),
                approval: FakeApprovals(true, onAsk: cancel.cancel),
              ),
              factory: (id) => RunBloc(runId: id),
            )
            .run(fakeRun(tools: {'ext__save'}, cancel: cancel))
            .timeout(const Duration(seconds: 2)),
        throwsA(isA<RunCancelledException>()),
      );
      await _settle();

      final record = (await journal.approvalsForRun(RunId('run-1'))).single;
      expect(record.granted, isFalse);
      expect(record.reason, 'cancelled');
      expect(tool.calls, 0, reason: 'a cancelled run never calls the tool');
    });

    test('a journal failure on the cancel path does not replace the '
        'cancellation', () async {
      late RunBloc bloc;
      final journal = FakeJournal()..failNextApprovalResolved = true;
      final cancel = CancelToken();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('never');
      });

      // The owner never answers, so the cancellation is what stops the run
      // while the request is still outstanding: the bridge's `catch` resolves
      // the request and its `approvalResolved` write fails (the fake throws
      // once), then `_stop` skips `denyPending` because the run was cancelled
      // rather than failed. Unlike the resolution-focused test below, this one
      // pins the durable request record: the approval was journalled exactly
      // once, and the failing resolution write still must not replace the
      // [RunCancelledException].
      await expectLater(
        service(
              deps: factory(
                llm: llm,
                journal: journal,
                registry: FakeRegistry((_) => ToolSet([tool])),
                policy: PolicyGate(const {Risk.write: Decision.ask}, true),
                approval: FakeApprovals(
                  true,
                  never: true,
                  onAsk: cancel.cancel,
                ),
              ),
              factory: (id) => bloc = RunBloc(runId: id),
            )
            .run(fakeRun(tools: {'ext__save'}, cancel: cancel))
            .timeout(const Duration(seconds: 2)),
        throwsA(isA<RunCancelledException>()),
      );
      await _settle();

      // The cancelled record is durable and the bloc transition is intact.
      expect(bloc.state.runState, RunState.cancelled);
      expect((runs.last as RunFinished).state, RunState.cancelled.name);
      expect(journal.approvalRecords, hasLength(1));
      expect(tool.calls, 0);
    });

    test('a resolution abandoned by a run stop survives a journal failure', () async {
      late RunBloc bloc;
      final journal = FakeJournal()..failNextApprovalResolved = true;
      final cancel = CancelToken();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('never');
      });

      // A cancel makes `_askWithCancellation` give up, so the bridge's `catch`
      // resolves the request; the write after it, from that catch block, fails
      // (the fake throws once). On the cancelled path `_stop` skips
      // `denyPending`, so the bridge's write is the one that fails. The
      // failure must not replace the [RunCancelledException].
      await expectLater(
        service(
              deps: factory(
                llm: llm,
                journal: journal,
                registry: FakeRegistry((_) => ToolSet([tool])),
                policy: PolicyGate(const {Risk.write: Decision.ask}, true),
                approval: FakeApprovals(
                  true,
                  never: true,
                  onAsk: cancel.cancel,
                ),
              ),
              factory: (id) => bloc = RunBloc(runId: id),
            )
            .run(fakeRun(tools: {'ext__save'}, cancel: cancel))
            .timeout(const Duration(seconds: 2)),
        throwsA(isA<RunCancelledException>()),
      );
      await _settle();

      expect(bloc.state.runState, RunState.cancelled);
      expect((runs.last as RunFinished).state, RunState.cancelled.name);
      expect(tool.calls, 0);
    });

    test('stops the run when a cancellation arrives while the approval service '
        'is outstanding', () async {
      late RunBloc bloc;
      final cancel = CancelToken();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('never');
      });

      // The owner never answers, so only cancellation can end the wait. The
      // bounded timeout fails the test instead of hanging it if the bridge
      // keeps waiting for the answer.
      await expectLater(
        service(
              deps: factory(
                llm: llm,
                registry: FakeRegistry((_) => ToolSet([tool])),
                policy: PolicyGate(const {Risk.write: Decision.ask}, true),
                approval: FakeApprovals(
                  true,
                  never: true,
                  onAsk: cancel.cancel,
                ),
              ),
              factory: (id) => bloc = RunBloc(runId: id),
            )
            .run(fakeRun(tools: {'ext__save'}, cancel: cancel))
            .timeout(const Duration(seconds: 2)),
        throwsA(isA<RunCancelledException>()),
      );
      await _settle();

      // The bridge denied the outstanding request, so the bloc left
      // `waitingApproval` and reached `cancelled` without settling to
      // `running` first.
      expect(bloc.state.runState, RunState.cancelled);
      expect(bloc.state.pendingApproval, isNull);
      expect(tool.calls, 0);
      expect((runs.last as RunFinished).state, RunState.cancelled.name);
      expect(approvals, hasLength(2));
      expect((approvals.last as ApprovalResolved).granted, isFalse);
    });

    test('closes the bloc exactly once on every terminal path', () async {
      Future<int> closeCount(
        Future<void> Function(RunBloc Function(RunId) blocFactory) body,
      ) async {
        late CountingRunBloc bloc;
        try {
          await body((id) => bloc = CountingRunBloc(runId: id));
        } catch (_) {
          // Cancellation and failures are rethrown by design; this test counts
          // the `close` calls, not the outcome.
        }
        return bloc.closeCount;
      }

      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');

      expect(
        await closeCount(
          (blocFactory) => service(
            deps: factory(llm: FakeLlm((call, messages) => _finalTurn('ok'))),
            factory: blocFactory,
          ).run(fakeRun()),
        ),
        1,
        reason: 'completed',
      );

      expect(
        await closeCount(
          (blocFactory) => service(
            deps: factory(
              llm: FakeLlm(
                (call, messages) => _toolTurn([_call('c$call', 'ext__a')]),
              ),
              registry: FakeRegistry((_) => ToolSet([FakeTool(fakeSpec('a'))])),
              policy: PolicyGate(const {Risk.read: Decision.allow}, false),
            ),
            factory: blocFactory,
          ).run(fakeRun(maxSteps: 1, tools: {'ext__a'})),
        ),
        1,
        reason: 'budget exceeded',
      );

      expect(
        await closeCount(
          (blocFactory) => service(
            deps: factory(llm: FakeLlm((call, messages) => _finalTurn('x'))),
            factory: blocFactory,
          ).run(fakeRun(cancel: CancelToken()..cancel())),
        ),
        1,
        reason: 'cancelled',
      );

      expect(
        await closeCount(
          (blocFactory) => service(
            deps: factory(
              llm: FakeLlm((call, messages) => throw StateError('boom')),
            ),
            factory: blocFactory,
          ).run(fakeRun()),
        ),
        1,
        reason: 'model error',
      );

      expect(
        await closeCount(
          (blocFactory) => service(
            deps: factory(
              llm: FakeLlm((call, messages) {
                if (call == 0) {
                  return _toolTurn([_call('c1', 'ext__save')]);
                }
                return _finalTurn('never');
              }),
              registry: FakeRegistry((_) => ToolSet([tool])),
              policy: PolicyGate(const {Risk.write: Decision.ask}, true),
              approval: FakeApprovals(false, error: StateError('channel down')),
            ),
            factory: blocFactory,
          ).run(fakeRun(tools: {'ext__save'})),
        ),
        1,
        reason: 'approval service threw',
      );
    });

    test('publishes run.started, the approvals, and run.finished with a '
        'non-null monotonic seq', () async {
      final journal = FakeJournal();
      final tool = FakeTool(fakeSpec('save', risk: Risk.write), output: 'ok');
      final llm = FakeLlm((call, messages) {
        if (call == 0) {
          return _toolTurn([_call('c1', 'ext__save')]);
        }
        return _finalTurn('done');
      });

      await service(
        deps: factory(
          llm: llm,
          journal: journal,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.write: Decision.ask}, true),
          approval: FakeApprovals(true),
        ),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun(tools: {'ext__save'}));
      await _settle();

      // Every state-changing event carries the `seq` of the lifecycle record
      // written before it was published (Q16, ADR-0021), so SSE can replay it.
      final started = runs.first as RunStarted;
      expect(started.seq, isNotNull);
      expect(started.at.isUtc, isTrue);
      final requested = approvals[0] as ApprovalRequested;
      expect(requested.seq, isNotNull);
      expect(requested.at.isUtc, isTrue);
      final resolved = approvals[1] as ApprovalResolved;
      expect(resolved.seq, isNotNull);
      expect(resolved.at.isUtc, isTrue);
      final finished = runs.last as RunFinished;
      expect(finished.at.isUtc, isTrue);
      expect(finished.seq, isNotNull);

      // Strictly increasing in publish order, and the run-finished position is
      // the lifecycle record's, not the last model call's.
      final seqs = <int>[
        started.seq!,
        requested.seq!,
        resolved.seq!,
        finished.seq!,
      ];
      for (var i = 1; i < seqs.length; i++) {
        expect(
          seqs[i],
          greaterThan(seqs[i - 1]),
          reason: 'a replay orders the events by seq',
        );
      }
      final calls = await journal.modelCallsForRun(RunId('run-1'));
      expect(calls, hasLength(2));
      expect(finished.seq, isNot(calls.last.seq));
      expect(
        journal.lifecycle.map((record) => record.seq),
        seqs,
        reason: 'the published positions are the journalled ones',
      );
      expect(
        journal.lifecycle.any(
          (record) =>
              record.seq == finished.seq &&
              record.event == LifecycleEvent.runFinished,
        ),
        isTrue,
        reason: 'run.finished carries its own lifecycle position',
      );
    });

    test('publishes run.finished with seq null when the lifecycle write '
        'fails, without changing the outcome', () async {
      late RunBloc bloc;
      final journal = FakeJournal()..failNextRunFinished = true;
      final llm = FakeLlm((call, messages) => _finalTurn('ok'));

      final result = await service(
        deps: factory(llm: llm, journal: journal),
        factory: (id) => bloc = RunBloc(runId: id),
      ).run(fakeRun());
      await _settle();

      // The run outcome is already decided: a lost lifecycle record is
      // preferable to turning a completed run into a failure (ADR-0021).
      expect(result, isA<RunCompleted>());
      expect(bloc.state.runState, RunState.completed);
      final finished = runs.last as RunFinished;
      expect(finished.state, RunState.completed.name);
      expect(finished.seq, isNull);
      expect(journal.lifecycle.map((record) => record.event), [
        LifecycleEvent.runStarted,
      ]);
    });

    test(
      'maps a model failure to RunFailedEvent and rethrows the error',
      () async {
        late RunBloc bloc;
        final failure = StateError('provider exploded');
        final llm = FakeLlm((call, messages) => throw failure);

        await expectLater(
          service(
            deps: factory(llm: llm),
            factory: (id) => bloc = RunBloc(runId: id),
          ).run(fakeRun()),
          throwsA(same(failure)),
        );
        await _settle();

        expect(bloc.state.runState, RunState.failed);
        expect((runs.last as RunFinished).state, RunState.failed.name);
        expect(bloc.state.steps, 0);
      },
    );

    test('projects partial steps before a failed run', () async {
      late RunBloc bloc;
      final tool = FakeTool(fakeSpec('a'), output: 'done');
      var calls = 0;
      final llm = FakeLlm((call, messages) {
        if (calls++ == 0) {
          return _toolTurn([_call('c1', 'ext__a')]);
        }
        throw StateError('second call failed');
      });

      await expectLater(
        service(
          deps: factory(
            llm: llm,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.read: Decision.allow}, false),
          ),
          factory: (id) => bloc = RunBloc(runId: id),
        ).run(fakeRun(tools: {'ext__a'})),
        throwsA(isA<StateError>()),
      );

      // The first model call succeeded, the second failed: one step.
      expect(bloc.state.runState, RunState.failed);
      expect(bloc.state.steps, 1);
    });

    test('does not project a failed model call as a completed step', () async {
      late RunBloc bloc;
      final llm = FakeLlm(
        (call, messages) => throw StateError('first call failed'),
      );

      await expectLater(
        service(
          deps: factory(llm: llm),
          factory: (id) => bloc = RunBloc(runId: id),
        ).run(fakeRun()),
        throwsA(isA<StateError>()),
      );

      expect(bloc.state.steps, 0);
    });

    group('a journal read failure does not change the outcome', () {
      test(
        'still publishes the terminal event when modelCallsForRun fails',
        () async {
          late RunBloc bloc;
          final journal = FakeJournal()..failOnModelCallsForRun = true;
          final llm = FakeLlm((call, messages) => _finalTurn('ok'));

          final result = await service(
            deps: factory(llm: llm, journal: journal),
            factory: (id) => bloc = RunBloc(runId: id),
          ).run(fakeRun());
          await _settle();

          expect(result, isA<RunCompleted>());
          expect(bloc.state.runState, RunState.completed);
          expect((runs.last as RunFinished).state, RunState.completed.name);
          // No projection: no step events were applied.
          expect(bloc.state.steps, 0);
        },
      );

      test('still publishes the terminal event when forRun fails', () async {
        late RunBloc bloc;
        final journal = FakeJournal()..failOnForRun = true;
        final llm = FakeLlm((call, messages) => _finalTurn('ok'));

        final result = await service(
          deps: factory(llm: llm, journal: journal),
          factory: (id) => bloc = RunBloc(runId: id),
        ).run(fakeRun());
        await _settle();

        expect(result, isA<RunCompleted>());
        expect(bloc.state.runState, RunState.completed);
        expect((runs.last as RunFinished).state, RunState.completed.name);
      });
    });

    test('uses the JournalingLlm decorator through AgentDepsFactory', () async {
      final journal = FakeJournal();
      final llm = FakeLlm((call, messages) => _finalTurn('ok'));

      await service(
        deps: factory(llm: llm, journal: journal),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun());

      expect(journal.modelStarts, 1);
      expect(journal.modelRecords, ['modelStarted']);
      final calls = await journal.modelCallsForRun(RunId('run-1'));
      expect(calls, hasLength(1));
      expect(calls.single.status, InvocationStatus.succeeded);
    });

    test('leaves the transcript seam unused (Q15)', () async {
      final journal = FakeJournal();
      final llm = FakeLlm((call, messages) => _finalTurn('ok'));

      await service(
        deps: factory(llm: llm, journal: journal),
        factory: (id) => RunBloc(runId: id),
      ).run(fakeRun());

      // Only model-call records: no transcript box, no prompt or reply text.
      // The run-lifecycle records are not part of `records`.
      expect(journal.records, ['modelStarted', 'finished succeeded 2']);
      expect(await journal.forRun(RunId('run-1')), isEmpty);
      final calls = await journal.modelCallsForRun(RunId('run-1'));
      expect(calls.single.error, isNull);
    });

    test('keeps events of concurrent runs separate', () async {
      final blocs = <String, RunBloc>{};
      final llm = FakeLlm((call, messages) => _finalTurn('ok'));

      final first = service(
        deps: factory(llm: llm),
        factory: (id) => blocs[id.value] = RunBloc(runId: id),
      ).run(fakeRun(id: RunId('run-a')));
      final second = service(
        deps: factory(llm: llm),
        factory: (id) => blocs[id.value] = RunBloc(runId: id),
      ).run(fakeRun(id: RunId('run-b')));
      await Future.wait<void>([first, second]);
      await _settle();

      expect(blocs.keys, containsAll(<String>['run-a', 'run-b']));
      expect(blocs['run-a']!.state.runState, RunState.completed);
      expect(blocs['run-b']!.state.runState, RunState.completed);
      expect(blocs['run-a']!.state.runId, RunId('run-a'));
      expect(blocs['run-b']!.state.runId, RunId('run-b'));

      // One started and one finished event per run, never crossed.
      final byRun = <String, List<AgentEvent>>{};
      for (final event in runs) {
        final id = switch (event) {
          RunStarted(:final runId) => runId,
          RunFinished(:final runId) => runId,
          RunDelta(:final runId) => runId,
          _ => 'other',
        };
        byRun.putIfAbsent(id, () => <AgentEvent>[]).add(event);
      }
      expect(byRun['run-a'], hasLength(2));
      expect(byRun['run-b'], hasLength(2));
      expect(byRun['run-a']!.first, isA<RunStarted>());
      expect(byRun['run-b']!.first, isA<RunStarted>());
      expect(byRun['run-a']!.last, isA<RunFinished>());
      expect(byRun['run-b']!.last, isA<RunFinished>());
    });

    test('replays the transcript into the same context on resume', () async {
      final transcript = FakeTranscriptStore();
      final signal = PauseSignal();
      final tool = FakeTool(
        fakeSpec('echo'),
        output: 'tool-out',
        onCall: signal.request,
      );
      final llm = FakeLlm((call, messages) {
        if (call == 0) return _toolTurn([_call('c1', 'ext__echo')]);
        return _finalTurn('done');
      });
      final svc = service(
        deps: factory(
          llm: llm,
          transcript: transcript,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.read: Decision.allow}, false),
        ),
        factory: (id) => RunBloc(runId: id),
      );
      final run = fakeRun(tools: {'ext__echo'});

      final paused = await svc.run(run, pause: signal);
      expect(paused, isA<RunPaused>());
      expect(transcript.entriesFor(run.id), isNotEmpty);

      // Determinism (section 29.3): replaying the transcript twice yields the
      // same context.
      List<String> texts(List<Message> messages) => [
        for (final message in messages) message.text,
      ];
      final first = await svc.rebuildContext(run);
      final second = await svc.rebuildContext(run);
      expect(texts(first), texts(second));
      // The rebuilt context is the base context plus every transcript message.
      final base = await const PromptContextBuilder().build(run);
      expect(first.length, base.length + transcript.entriesFor(run.id).length);

      final resumed = await svc.resume(run, pause: PauseSignal());
      expect(resumed, isA<RunCompleted>());
      // The resumed loop's first request is the rebuilt context, and the tool
      // that ran before the pause did not run again.
      expect(texts(llm.requests[1]), texts(first));
      expect(tool.calls, 1);
    });

    test(
      'resume rebuilds from the last compaction record and is deterministic',
      () async {
        final journal = FakeJournal();
        final transcript = FakeTranscriptStore();
        final run = fakeRun();
        for (final text in ['one', 'two', 'three', 'four']) {
          await transcript.appendTranscript(
            run.id,
            Message.assistant(text),
            taints: const {},
          );
        }
        await journal.appendCompaction(
          runId: run.id,
          fromSeq: 1,
          toSeq: 2,
          summary: 'earlier summary',
          taints: {UntrustedSource('web__fetch')},
        );
        final svc = service(
          deps: factory(
            llm: FakeLlm((call, messages) => _finalTurn('ok')),
            journal: journal,
            transcript: transcript,
          ),
          factory: (id) => RunBloc(runId: id),
        );

        List<String> texts(List<Message> messages) => [
          for (final message in messages) message.text,
        ];
        final first = await svc.rebuildContext(run);
        final second = await svc.rebuildContext(run);
        expect(texts(first), texts(second));

        final base = await const PromptContextBuilder().build(run);
        expect(texts(first), [
          ...texts(base),
          'earlier summary',
          'three',
          'four',
        ]);
        expect(first[base.length].role, MessageRole.assistant);
      },
    );

    test('a compaction record past the transcript is ignored', () async {
      final journal = FakeJournal();
      final transcript = FakeTranscriptStore();
      final run = fakeRun();
      await transcript.appendTranscript(
        run.id,
        Message.assistant('one'),
        taints: const {},
      );
      await transcript.appendTranscript(
        run.id,
        Message.assistant('two'),
        taints: const {},
      );
      await journal.appendCompaction(
        runId: run.id,
        fromSeq: 1,
        toSeq: 99,
        summary: 'corrupt summary',
        taints: const {},
      );
      final svc = service(
        deps: factory(
          llm: FakeLlm((call, messages) => _finalTurn('ok')),
          journal: journal,
          transcript: transcript,
        ),
        factory: (id) => RunBloc(runId: id),
      );

      final rebuilt = await svc.rebuildContext(run);
      final texts = [for (final message in rebuilt) message.text];
      final base = await const PromptContextBuilder().build(run);
      expect(texts, [for (final message in base) message.text, 'one', 'two']);
      expect(texts, isNot(contains('corrupt summary')));
    });

    test('two compactions in one run merge their ranges and resume matches the '
        'live context', () async {
      final journal = FakeJournal();
      final transcript = FakeTranscriptStore();
      final run = fakeRun(
        id: RunId('run-two-compactions'),
        maxSteps: 12,
        tools: {'ext__read'},
      );
      final tool = FakeTool(fakeSpec('read'), output: 'x' * 400);
      var mainCalls = 0;
      var summaryCalls = 0;
      final llm = FakeLlm((call, messages) {
        final isSummary =
            messages.isNotEmpty &&
            messages.first.role == MessageRole.system &&
            messages.first.text.contains(
              'Summarize the earlier turns of a task',
            );
        if (isSummary) {
          summaryCalls++;
          return _finalTurn('summary $summaryCalls');
        }
        mainCalls++;
        if (mainCalls <= 4) {
          return _toolTurn([_call('c$mainCalls', 'ext__read')]);
        }
        return _finalTurn('done');
      });
      final svc = service(
        deps: factory(
          llm: llm,
          journal: journal,
          transcript: transcript,
          registry: FakeRegistry((_) => ToolSet([tool])),
          policy: PolicyGate(const {Risk.read: Decision.allow}, false),
          contextWindowTokens: 10,
        ),
        factory: (id) => RunBloc(runId: id),
      );

      final result = await svc.run(run);

      expect(result, isA<RunCompleted>());
      final records = await journal.compactionsForRun(run.id);
      expect(records, hasLength(2));
      expect(records.first.fromSeq, 1);
      expect(records.first.toSeq, 2);
      // The second range includes the first summary, so it extends the
      // coverage instead of summarizing only the summary.
      expect(records.last.fromSeq, 1);
      expect(records.last.toSeq, 4);
      expect(summaryCalls, 2, reason: 'not one summary call per step');

      List<String> texts(List<Message> messages) => [
        for (final message in messages) message.text,
      ];
      final rebuilt = await svc.rebuildContext(run);
      // The live context is the last model request plus its reply.
      final live = [...texts(llm.requests.last), 'done'];
      expect(texts(rebuilt), live);
      expect(texts(await svc.rebuildContext(run)), texts(rebuilt));
    });

    test('an inverted compaction record is treated as corrupt', () async {
      final journal = FakeJournal();
      final transcript = FakeTranscriptStore();
      final run = fakeRun();
      for (var seq = 1; seq <= 4; seq++) {
        await transcript.appendTranscript(
          run.id,
          Message.assistant('entry $seq'),
          taints: const {},
        );
      }
      await journal.appendCompaction(
        runId: run.id,
        fromSeq: 4,
        toSeq: 2,
        summary: 'inverted',
        taints: const {},
      );
      final svc = service(
        deps: factory(
          llm: FakeLlm((call, messages) => _finalTurn('ok')),
          journal: journal,
          transcript: transcript,
        ),
        factory: (id) => RunBloc(runId: id),
      );

      final rebuilt = await svc.rebuildContext(run);
      final base = await const PromptContextBuilder().build(run);
      // The full transcript, with no summary and no duplicated overlap.
      expect(
        [for (final message in rebuilt) message.text],
        [
          for (final message in base) message.text,
          'entry 1',
          'entry 2',
          'entry 3',
          'entry 4',
        ],
      );
    });

    test(
      'resume preserves entries before the compaction record fromSeq',
      () async {
        final journal = FakeJournal();
        final transcript = FakeTranscriptStore();
        final run = fakeRun();
        for (var seq = 1; seq <= 4; seq++) {
          await transcript.appendTranscript(
            run.id,
            Message.assistant('entry $seq'),
            taints: const {},
          );
        }
        await journal.appendCompaction(
          runId: run.id,
          fromSeq: 2,
          toSeq: 3,
          summary: 'middle',
          taints: const {},
        );
        final svc = service(
          deps: factory(
            llm: FakeLlm((call, messages) => _finalTurn('ok')),
            journal: journal,
            transcript: transcript,
          ),
          factory: (id) => RunBloc(runId: id),
        );

        final rebuilt = await svc.rebuildContext(run);
        final base = await const PromptContextBuilder().build(run);
        final texts = [for (final message in rebuilt) message.text];
        expect(texts, [
          for (final message in base) message.text,
          'entry 1',
          'middle',
          'entry 4',
        ]);
        final again = await svc.rebuildContext(run);
        expect([for (final message in again) message.text], texts);
      },
    );

    test(
      'resume, compact, then resume again keeps the earlier history',
      () async {
        final journal = FakeJournal();
        final transcript = FakeTranscriptStore();
        final run = fakeRun(
          id: RunId('run-resume-compact'),
          maxSteps: 12,
          tools: {'ext__read'},
        );
        for (var seq = 1; seq <= 6; seq++) {
          await transcript.appendTranscript(
            run.id,
            Message.assistant('entry $seq'),
            taints: const {},
          );
        }
        await journal.appendCompaction(
          runId: run.id,
          fromSeq: 1,
          toSeq: 4,
          summary: 'S1',
          taints: const {},
        );
        final tool = FakeTool(fakeSpec('read'), output: 'x' * 400);
        var mainCalls = 0;
        var summaryCalls = 0;
        final llm = FakeLlm((call, messages) {
          final isSummary =
              messages.isNotEmpty &&
              messages.first.role == MessageRole.system &&
              messages.first.text.contains(
                'Summarize the earlier turns of a task',
              );
          if (isSummary) {
            summaryCalls++;
            return _finalTurn('S2');
          }
          mainCalls++;
          if (mainCalls <= 2) {
            return _toolTurn([_call('c$mainCalls', 'ext__read')]);
          }
          return _finalTurn('done');
        });
        final svc = service(
          deps: factory(
            llm: llm,
            journal: journal,
            transcript: transcript,
            registry: FakeRegistry((_) => ToolSet([tool])),
            policy: PolicyGate(const {Risk.read: Decision.allow}, false),
            contextWindowTokens: 10,
          ),
          factory: (id) => RunBloc(runId: id),
        );

        final result = await svc.resume(run, pause: PauseSignal());

        expect(result, isA<RunCompleted>());
        expect(summaryCalls, 1);
        final records = await journal.compactionsForRun(run.id);
        expect(records, hasLength(2));
        // The new record extends the previous summary's coverage; it must not
        // start at a later seq and drop entries 1..4 on the next resume.
        expect(records.last.fromSeq, 1);
        expect(records.last.toSeq, 6);

        List<String> texts(List<Message> messages) => [
          for (final message in messages) message.text,
        ];
        final rebuilt = await svc.rebuildContext(run);
        final live = [...texts(llm.requests.last), 'done'];
        expect(texts(rebuilt), live);
        expect(texts(rebuilt), contains('S2'));
        expect(texts(rebuilt), isNot(contains('S1')));
        expect(texts(await svc.rebuildContext(run)), texts(rebuilt));
      },
    );

    test('resumes from the transcript after a crash, with no process memory', () async {
      final transcript = FakeTranscriptStore();
      final signal = PauseSignal();
      final crashTool = FakeTool(
        fakeSpec('echo'),
        output: 'tool-out',
        onCall: signal.request,
      );
      final llmA = FakeLlm((call, messages) {
        if (call == 0) return _toolTurn([_call('c1', 'ext__echo')]);
        return _finalTurn('never');
      });
      final svcA = service(
        deps: factory(
          llm: llmA,
          transcript: transcript,
          registry: FakeRegistry((_) => ToolSet([crashTool])),
          policy: PolicyGate(const {Risk.read: Decision.allow}, false),
        ),
        factory: (id) => RunBloc(runId: id),
      );
      final run = fakeRun(tools: {'ext__echo'});
      expect(await svcA.run(run, pause: signal), isA<RunPaused>());

      // A new process: a fresh service and model that share only the transcript
      // store, so the context can only come from the transcript.
      final llmB = FakeLlm((call, messages) => _finalTurn('recovered'));
      final svcB = service(
        deps: factory(
          llm: llmB,
          journal: FakeJournal(),
          transcript: transcript,
          registry: FakeRegistry((_) => ToolSet([FakeTool(fakeSpec('echo'))])),
          policy: PolicyGate(const {Risk.read: Decision.allow}, false),
        ),
        factory: (id) => RunBloc(runId: id),
      );
      final resumed = await svcB.resume(run);
      expect(resumed, isA<RunCompleted>());
      // The first request of the new process carries the pre-crash tool result.
      final first = llmB.requests.single;
      expect(first.any((message) => message.role == MessageRole.tool), isTrue);
    });
  });
}

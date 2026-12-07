// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The run registry's pause and resume actions
/// (docs/spec/task-mode.md, section 29.3; docs/plan/M6.md Step 12).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import '../../application/agent_fakes.dart';
import '../../application/extension_fakes.dart';

/// A turn in which the model only requests [calls].
Turn _toolTurn(List<ToolCall> calls) =>
    Turn('', Message.assistant('', calls), calls);

/// A turn with a final reply and no tool calls.
Turn _finalTurn(String text) => Turn(text, Message.assistant(text), const []);

/// A well-formed call of the tool [name].
ToolCall _call(String id, String name) =>
    ToolCall.valid(id: id, name: name, input: const {'q': 'x'});

/// A [ToolPort] that runs [onCall], signals [entered], and then blocks until
/// [gate] completes, so a test can hold the loop inside a step.
final class _BlockingTool(
  @override final ToolSpec spec,
  final Completer<void> gate,
  final void Function()? onCall,
) implements ToolPort {
  /// Completes when [call] is entered.
  final Completer<void> entered = Completer<void>();

  /// Number of calls.
  int calls = 0;

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async {
    calls++;
    onCall?.call();
    if (!entered.isCompleted) entered.complete();
    await gate.future;
    return 'ok';
  }
}

/// A [HostFileWriter] that records each write in the shared [log] and updates
/// [files], so a test can assert the journal record precedes the file change.
final class _LogWriter implements HostFileWriter {
  new(this.log, this.files);

  final EventLog log;
  final Map<String, List<int>> files;

  @override
  Future<void> write(String path, List<int> bytes) async {
    log.add('effect $path');
    files[path] = bytes;
  }
}

/// A [CheckpointRestorer] that writes fixed content for each file through
/// [writer], so a test can drive a rollback without a real artifact store.
final class _FakeRestorer implements CheckpointRestorer {
  new(this.writer);

  final HostFileWriter writer;

  @override
  Future<CheckpointRestoreOutcome> restore(Checkpoint checkpoint) async {
    for (final file in checkpoint.files) {
      await writer.write(file.path, const [1, 2, 3]);
    }
    return const CheckpointRestored();
  }
}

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
    CheckpointRestorer? restorer,
    RunHostScope Function(RunId runId, String? root)? hostScope,
    Profile? activeProfile,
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
      decisionSink: ApprovalDecisionSink(),
    );
    return RunRegistry(
      service: service,
      journal: journal,
      publisher: publisher,
      restorer: restorer,
      hostScope: hostScope,
    )..profile = activeProfile ?? profile();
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

    test('a resume during the pause window waits for the prior loop to unwind', () async {
      final journal = FakeJournal();
      final transcript = FakeTranscriptStore();
      final gate = Completer<void>();
      late RunRegistry registry;
      // The tool requests the pause and then blocks, so the loop is still
      // inside the step when the pause is requested: the signal is set but the
      // loop has not observed it at the next step boundary yet.
      final tool = _BlockingTool(
        fakeSpec('echo'),
        gate,
        () => unawaited(registry.pauseRun('run-0')),
      );
      final llm = FakeLlm((call, messages) {
        if (call == 0) return _toolTurn([_call('c1', 'ext__echo')]);
        return _finalTurn('done');
      });
      registry = buildRegistry(
        llm: llm,
        registry: FakeRegistry((_) => ToolSet([tool])),
        journal: journal,
        transcript: transcript,
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      await tool.entered.future;
      // The pause is recorded at once, but the loop is still in the step.
      expect((await registry.getRun('run-0'))!.state, RunState.paused);

      // Resume in the pause window. The registry must await the prior loop
      // before starting a new one, so no second loop runs while the first is
      // still unwinding.
      final resuming = registry.resumeRun('run-0');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // Only the first step's model call happened: a concurrent second loop
      // would already have issued its own model call.
      expect(llm.requests, hasLength(1));

      // Let the first loop finish the step and observe the still-set pause.
      gate.complete();
      expect(await resuming, isA<RunActionApplied>());

      final completed = await _awaitState(
        registry,
        'run-0',
        RunState.completed,
      );
      expect(completed.state, RunState.completed);
      // Exactly two model calls: the original step and the resumed final turn.
      expect(llm.requests, hasLength(2));
      // The tool ran once; the resumed loop continued from the transcript.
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

  group('RunRegistry host scope', () {
    test('a task run publishes a scope rooted at the run fsRoots', () async {
      RunHostScope? seen;
      final roots = <String?>[];
      final registry = buildRegistry(
        llm: FakeLlm((call, messages) {
          seen = RunHostScope.current;
          return _finalTurn('ok');
        }),
        registry: FakeRegistry((_) => ToolSet(const [])),
        journal: FakeJournal(),
        transcript: FakeTranscriptStore(),
        activeProfile: Profile(
          'task',
          'local',
          'task',
          const [],
          Budget(10, 60_000, const Duration(seconds: 30), 2_048),
          const {Risk.read: Decision.allow},
          const {},
          MemoryRights.propose,
          TaskConfig(workspace: Workspace('/data/ws', const [])),
        ),
        hostScope: (runId, root) {
          roots.add(root);
          return RunHostScope(
            runId: runId,
            root: root,
            factory: FakeHostApiFactory(),
            builtInExtensionId: 'workspace',
            builtInApproval: EffectiveApproval.none(),
          );
        },
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(roots, ['/data/ws']);
      expect(seen, isNotNull);
      expect(seen!.runId.value, 'run-0');
      expect(seen!.root, '/data/ws');
      // The scope closes when the run body finishes, so a resume gets a fresh
      // one rather than reusing this host.
      expect(seen!.isClosed, isTrue);
    });

    test('a chat run publishes a scope with no root', () async {
      RunHostScope? seen;
      final roots = <String?>[];
      final registry = buildRegistry(
        llm: FakeLlm((call, messages) {
          seen = RunHostScope.current;
          return _finalTurn('ok');
        }),
        registry: FakeRegistry((_) => ToolSet(const [])),
        journal: FakeJournal(),
        transcript: FakeTranscriptStore(),
        activeProfile: Profile(
          'chat',
          'local',
          'chat',
          const [],
          Budget(10, 60_000, const Duration(seconds: 30), 2_048),
          const {Risk.read: Decision.allow},
          const {},
        ),
        hostScope: (runId, root) {
          roots.add(root);
          return RunHostScope(
            runId: runId,
            root: root,
            factory: FakeHostApiFactory(),
            builtInExtensionId: 'workspace',
            builtInApproval: EffectiveApproval.none(),
          );
        },
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'chat', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(roots, [null]);
      expect(seen, isNotNull);
      expect(seen!.root, isNull);
    });

    test('no builder leaves the run body unwrapped', () async {
      RunHostScope? seen;
      final registry = buildRegistry(
        llm: FakeLlm((call, messages) {
          seen = RunHostScope.current;
          return _finalTurn('ok');
        }),
        registry: FakeRegistry((_) => ToolSet(const [])),
        journal: FakeJournal(),
        transcript: FakeTranscriptStore(),
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(seen, isNull);
    });
  });

  group('RunRegistry restore', () {
    test('a rollback is journaled before the files change', () async {
      final log = EventLog();
      final journal = FakeJournal(log);
      final files = <String, List<int>>{};
      final registry = buildRegistry(
        llm: FakeLlm((call, messages) => _finalTurn('ok')),
        registry: FakeRegistry((_) => ToolSet(const [])),
        journal: journal,
        transcript: FakeTranscriptStore(),
        restorer: _FakeRestorer(_LogWriter(log, files)),
      );
      await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);
      await journal.putCheckpoint(
        Checkpoint(
          RunId('run-0'),
          'cp1',
          [CheckpointFile('/data/out.txt', 'abc123', true)],
          0,
          DateTime.utc(2026),
        ),
      );

      final result = await registry.restoreRun('run-0', 'cp1');

      expect(result, isA<RunActionApplied>());
      expect(files['/data/out.txt'], [1, 2, 3]);
      // The rollback record reaches the journal before the writer changes the
      // file (invariant 5; section 29.2).
      expect(
        log.entries.indexOf('journal.hostEffect /data/out.txt'),
        lessThan(log.entries.indexOf('effect /data/out.txt')),
      );
    });

    test('a journaling failure aborts the restore (fail-closed)', () async {
      final log = EventLog();
      final journal = FakeJournal(log)..failOnAppendHostEffect = true;
      final files = <String, List<int>>{};
      final registry = buildRegistry(
        llm: FakeLlm((call, messages) => _finalTurn('ok')),
        registry: FakeRegistry((_) => ToolSet(const [])),
        journal: journal,
        transcript: FakeTranscriptStore(),
        restorer: _FakeRestorer(_LogWriter(log, files)),
      );
      await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);
      await journal.putCheckpoint(
        Checkpoint(
          RunId('run-0'),
          'cp1',
          [CheckpointFile('/data/out.txt', 'abc123', true)],
          0,
          DateTime.utc(2026),
        ),
      );

      final result = await registry.restoreRun('run-0', 'cp1');

      expect(result, isA<RunActionConflict>());
      // The writer never ran: no file changed.
      expect(files, isEmpty);
      expect(log, isNot(contains('effect /data/out.txt')));
    });
  });

  group('RunRegistry createRun fsRoots mapping', () {
    RunRegistry buildCapturingRegistry(Profile profile, FakeContext context) {
      final publisher = StatePublisher.withLimits(capacity: 64);
      final service = RunService(
        deps: AgentDepsFactory(
          FakeLlm((call, messages) => _finalTurn('ok')),
          FakeRegistry((_) => ToolSet(const [])),
          FakeJournal(),
          PolicyGate(const {Risk.read: Decision.allow}, false),
          FakeApprovals(true),
          const FailClosedAgentConfig(),
          context,
          FakeTranscriptStore(),
        ),
        publisher: publisher,
        approvalsBloc: ApprovalsBloc(),
        decisionSink: ApprovalDecisionSink(),
      );
      return RunRegistry(
        service: service,
        journal: FakeJournal(),
        publisher: publisher,
      )..profile = profile;
    }

    test('a task profile maps its workspace root to fsRoots', () async {
      final context = FakeContext();
      final registry = buildCapturingRegistry(
        Profile(
          'task',
          'local',
          'task',
          const ['ext__echo'],
          Budget(10, 60_000, const Duration(seconds: 30), 2_048),
          const {Risk.read: Decision.allow},
          const {},
          MemoryRights.propose,
          TaskConfig(workspace: Workspace('/data/ws', const [])),
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'task', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(context.builds, 1);
      expect(context.lastRun?.capabilities.fsRoots, ['/data/ws']);
    });

    test('a non-task profile maps to empty fsRoots', () async {
      final context = FakeContext();
      final registry = buildCapturingRegistry(
        Profile(
          'chat',
          'local',
          'chat',
          const [],
          Budget(10, 60_000, const Duration(seconds: 30), 2_048),
          const {Risk.read: Decision.allow},
          const {},
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'chat', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(context.builds, 1);
      expect(context.lastRun?.capabilities.fsRoots, isEmpty);
    });
  });

  group('RunRegistry createRun mode', () {
    RunRegistry buildCapturingRegistry(Profile profile, FakeContext context) {
      final publisher = StatePublisher.withLimits(capacity: 64);
      final service = RunService(
        deps: AgentDepsFactory(
          FakeLlm((call, messages) => _finalTurn('ok')),
          FakeRegistry((_) => ToolSet(const [])),
          FakeJournal(),
          PolicyGate(const {Risk.read: Decision.allow}, false),
          FakeApprovals(true),
          const FailClosedAgentConfig(),
          context,
          FakeTranscriptStore(),
        ),
        publisher: publisher,
        approvalsBloc: ApprovalsBloc(),
        decisionSink: ApprovalDecisionSink(),
      );
      return RunRegistry(
        service: service,
        journal: FakeJournal(),
        publisher: publisher,
      )..profile = profile;
    }

    test('createRun honors request.mode (resident)', () async {
      final context = FakeContext();
      final registry = buildCapturingRegistry(
        Profile(
          'assistant',
          'local',
          'resident',
          const [],
          Budget(10, 60_000, const Duration(seconds: 30), 2_048),
          const {Risk.read: Decision.allow},
          const {},
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(
          profile: 'assistant',
          input: 'hi',
          mode: RunMode.resident,
        ),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(context.lastRun?.mode, RunMode.resident);
    });

    test('createRun defaults to task when mode is absent', () async {
      final context = FakeContext();
      final registry = buildCapturingRegistry(
        Profile(
          'assistant',
          'local',
          'task',
          const [],
          Budget(10, 60_000, const Duration(seconds: 30), 2_048),
          const {Risk.read: Decision.allow},
          const {},
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      expect(context.lastRun?.mode, RunMode.task);
    });

    test('a task run without a budget block gets Budget.task', () async {
      final context = FakeContext();
      // The loader marks an absent `budget` block, and the parsed value stays
      // Budget.standard (ADR-0049).
      final registry = buildCapturingRegistry(
        Profile(
          'assistant',
          'local',
          'task',
          const [],
          Budget.standard(),
          const {Risk.read: Decision.allow},
          const {},
          MemoryRights.propose,
          null,
          false,
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      final budget = context.lastRun!.budget;
      expect(budget.maxSteps, 200);
      expect(budget.maxDuration, const Duration(hours: 8));
      expect(budget.maxTokens, 60_000);
      expect(budget.maxOutputTokens, 2_048);
    });

    test('an explicit budget wins', () async {
      final context = FakeContext();
      final explicit = Budget(24, 10_000, const Duration(minutes: 5), 512);
      final registry = buildCapturingRegistry(
        Profile(
          'assistant',
          'local',
          'task',
          const [],
          explicit,
          const {Risk.read: Decision.allow},
          const {},
          // A profile built in code supplies its budget explicitly: the
          // default `budgetConfigured: true` makes it win.
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      final budget = context.lastRun!.budget;
      expect(budget.maxSteps, 24);
      expect(budget.maxTokens, 10_000);
      expect(budget.maxDuration, const Duration(minutes: 5));
      expect(budget.maxOutputTokens, 512);
    });

    test('a task run with an explicit standard budget keeps the standard limits', () async {
      final context = FakeContext();
      // An explicit block wins even when it equals Budget.standard(), which is
      // why the flag cannot be inferred by comparing the parsed budget.
      final registry = buildCapturingRegistry(
        Profile(
          'assistant',
          'local',
          'task',
          const [],
          Budget.standard(),
          const {Risk.read: Decision.allow},
          const {},
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      final budget = context.lastRun!.budget;
      expect(budget.maxSteps, 12);
      expect(budget.maxDuration, const Duration(seconds: 180));
    });

    test('a chat run keeps the profile budget', () async {
      final context = FakeContext();
      final profileBudget = Budget(7, 1_234, const Duration(seconds: 9), 64);
      final registry = buildCapturingRegistry(
        Profile(
          'assistant',
          'local',
          'chat',
          const [],
          profileBudget,
          const {Risk.read: Decision.allow},
          const {},
          MemoryRights.propose,
          null,
          false,
        ),
        context,
      );

      await registry.createRun(
        const RunCreateRequest(
          profile: 'assistant',
          input: 'hi',
          mode: RunMode.chat,
        ),
      );
      await _awaitState(registry, 'run-0', RunState.completed);

      final budget = context.lastRun!.budget;
      expect(budget.maxSteps, 7);
      expect(budget.maxTokens, 1_234);
      expect(budget.maxDuration, const Duration(seconds: 9));
      expect(budget.maxOutputTokens, 64);
    });
  });

  group('DaemonHostFileReader', () {
    test('returns the bytes of an existing file', () async {
      final dir = await Directory.systemTemp.createTemp('host_reader_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/a.txt')..writeAsStringSync('hello');

      final bytes = await DaemonHostFileReader(dir.path).read('a.txt');

      expect(bytes, utf8.encode('hello'));
      expect(file.existsSync(), isTrue);
    });

    test('a missing file yields null (fail-closed swallow)', () async {
      final dir = await Directory.systemTemp.createTemp('host_reader_');
      addTearDown(() => dir.delete(recursive: true));

      final bytes = await DaemonHostFileReader(dir.path).read('missing.txt');

      expect(bytes, isNull);
    });

    test('a path escape propagates rather than yielding null', () async {
      final dir = await Directory.systemTemp.createTemp('host_reader_');
      addTearDown(() => dir.delete(recursive: true));

      expect(
        () => DaemonHostFileReader(dir.path).read('../etc/passwd'),
        throwsA(isA<InvalidPathException>()),
      );
    });
  });
}

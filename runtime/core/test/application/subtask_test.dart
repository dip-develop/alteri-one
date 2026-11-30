// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import 'agent_fakes.dart';

/// A [SubtaskRunner] that records the request and child run it received and
/// returns [outcome], so a test can assert what the tool built.
final class RecordingRunner {
  /// The requests seen, in order.
  final List<SubtaskRequest> requests = [];

  /// The child runs seen, in order.
  final List<Run> children = [];

  /// The outcome returned on every call.
  final SubtaskOutcome outcome;

  /// Creates the runner that returns [outcome].
  new(this.outcome);

  /// The [SubtaskRunner] to pass to the tool.
  Future<SubtaskOutcome> call(SubtaskRequest request, Run child) async {
    requests.add(request);
    children.add(child);
    return outcome;
  }
}

/// An [ApprovalService] that records the runs it was asked about.
final class RecordingApprovals implements ApprovalService {
  /// The runs of the calls, in order.
  final List<Run> runs = [];

  @override
  Future<bool> ask(Run run, ToolSpec tool, Map<String, Object?> input) async {
    runs.add(run);
    return true;
  }
}

void main() {
  Run parent({
    Set<String> tools = const {'a__one', 'a__two'},
    List<String> fsRoots = const [],
    int depth = 0,
    Budget? budget,
    Set<UntrustedSource> taints = const {},
  }) => Run(
    id: RunId('run-1'),
    profile: 'test',
    mode: RunMode.task,
    prompt: 'do it',
    budget: budget ?? Budget(200, 60_000, const Duration(hours: 8), 2_048),
    capabilities: RunCapabilities(
      tools,
      const {},
      fsRoots,
      MemoryRights.propose,
    ),
    taints: taints,
    cancel: CancelToken(),
    depth: depth,
  );

  group('rights narrowing', () {
    test(
      'a subtask gets the intersection of the request with the parent',
      () async {
        final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
        final tool = SubtaskSpawnTool(
          parent: parent(),
          runner: runner.call,
          approvals: RecordingApprovals(),
          ledger: BudgetLedger(parent().budget),
        );

        await tool.call(const {
          'goal': 'sub',
          'tools': ['a__one', 'b__three'],
        }, CancelToken());

        final child = runner.children.single;
        // `b__three` is not a parent right, so it is dropped.
        expect(child.capabilities.tools, {'a__one'});
        // The request the runner saw is the raw ask, not the narrowed set.
        expect(runner.requests.single.tools, {'a__one', 'b__three'});
      },
    );

    test('a subtask never receives a right its parent lacks', () async {
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parent(tools: const {'a__one'}),
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parent().budget),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one', 'a__two'],
      }, CancelToken());

      expect(runner.children.single.capabilities.tools, {'a__one'});
    });

    test('fs roots narrow to those under a parent root', () async {
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final parentRun = parent(fsRoots: const ['/work']);
      final tool = SubtaskSpawnTool(
        parent: parentRun,
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parentRun.budget),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      // The request carries no fs roots, so the child gets none; the parent's
      // roots are never widened.
      expect(runner.children.single.capabilities.fsRoots, isEmpty);
    });
  });

  group('budget reservation', () {
    test('the subtask budget is subtracted from the parent', () async {
      final parentRun = parent(
        budget: Budget(200, 60_000, const Duration(hours: 8), 2_048),
      );
      final ledger = BudgetLedger(parentRun.budget);
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parentRun,
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: ledger,
        share: Budget(50, 20_000, const Duration(minutes: 30), 2_048),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      // The child may spend the reserved share ...
      expect(runner.children.single.budget.maxSteps, 50);
      // ... and the parent has that share subtracted.
      expect(ledger.remaining.maxSteps, 150);
      expect(ledger.remaining.maxTokens, 40_000);
    });

    test('a reservation is clamped to what the parent has left', () async {
      final parentRun = parent(
        budget: Budget(10, 1_000, const Duration(minutes: 5), 2_048),
      );
      final ledger = BudgetLedger(parentRun.budget);
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parentRun,
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: ledger,
        share: Budget(50, 20_000, const Duration(minutes: 30), 2_048),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      // The child cannot get more than the parent had.
      expect(runner.children.single.budget.maxSteps, 10);
      expect(ledger.remaining.maxSteps, 0);
    });

    test('a reservation lowers the parent loop effective budget', () async {
      final parentRun = parent(
        tools: const {'a__one', 'task__spawn'},
        budget: Budget(6, 60_000, const Duration(hours: 8), 2_048),
      );
      final ledger = BudgetLedger(parentRun.budget);
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parentRun,
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: ledger,
        share: Budget(4, 20_000, const Duration(minutes: 30), 2_048),
      );
      final calls = [
        ToolCall.valid(
          id: 'c0',
          name: 'task__spawn',
          input: const {
            'goal': 'sub',
            'tools': ['a__one'],
          },
        ),
      ];
      // The model asks to spawn on every turn, so each step reserves more.
      final llm = FakeLlm(
        (call, messages) => Turn('', Message.assistant('', calls), calls),
      );

      final result = await runAgent(
        parentRun,
        AgentDeps(
          llm,
          FakeRegistry((_) => ToolSet([tool])),
          FakeJournal(),
          PolicyGate(const {Risk.read: Decision.allow}, false),
          RecordingApprovals(),
          FakeConfig(),
          FakeContext(),
          UntrustedBoundary.fromHex('00112233445566778899aabbccddeeff'),
          null,
          budget: ledger,
        ),
      );

      // The parent budget is 6 steps; two spawns reserve 4 + 2, so the loop
      // stops at `budgetExceeded` after two steps, not the original six.
      expect(result, isA<RunBudgetExceeded>());
      expect(llm.requests, hasLength(2));
      expect(ledger.remaining.maxSteps, 0);
    });
  });

  group('depth cap', () {
    test('a run at the depth cap cannot spawn', () async {
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parent(depth: 2),
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parent().budget),
      );

      await expectLater(
        tool.call(const {
          'goal': 'sub',
          'tools': ['a__one'],
        }, CancelToken()),
        throwsA(isA<Exception>()),
      );
      expect(runner.children, isEmpty);
    });

    test('a child run is one level deeper than its parent', () async {
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parent(),
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parent().budget),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      expect(runner.children.single.depth, 1);
    });
  });

  group('taint propagation', () {
    test("a subtask's tainted result taints the parent", () async {
      final parentRun = parent();
      final runner = RecordingRunner(
        SubtaskOutcome('done', {UntrustedSource('web__fetch')}, true),
      );
      final tool = SubtaskSpawnTool(
        parent: parentRun,
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parentRun.budget),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      expect(
        parentRun.taints.map((taint) => taint.value),
        contains('web__fetch'),
      );
    });

    test('a clean subtask leaves the parent clean', () async {
      final parentRun = parent();
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parentRun,
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parentRun.budget),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      expect(parentRun.taints, isEmpty);
    });
  });

  group('approval routing', () {
    test('the subtask is given the parent approval service', () async {
      final approvals = RecordingApprovals();
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parent(),
        runner: runner.call,
        approvals: approvals,
        ledger: BudgetLedger(parent().budget),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      // The tool exposes the parent's service, so a subtask's ask reaches the
      // owner through the parent's channel.
      expect(tool.approvals, same(approvals));
    });

    test('a subtask run id is marked as a subtask', () async {
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parent(),
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parent().budget),
      );

      await tool.call(const {
        'goal': 'sub',
        'tools': ['a__one'],
      }, CancelToken());

      expect(runner.children.single.id.value, contains('subtask'));
      expect(runner.children.single.mode, RunMode.task);
    });
  });

  group('input validation', () {
    test('a spawn without a goal is refused', () async {
      final runner = RecordingRunner(const SubtaskOutcome('done', {}, true));
      final tool = SubtaskSpawnTool(
        parent: parent(),
        runner: runner.call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parent().budget),
      );

      await expectLater(
        tool.call(const {
          'tools': ['a__one'],
        }, CancelToken()),
        throwsA(isA<Exception>()),
      );
      expect(runner.children, isEmpty);
    });
  });

  group('SubtaskToolRegistry', () {
    test('exposes task__spawn for the run it serves', () {
      final registry = SubtaskToolRegistry(
        parent: parent(),
        runner: RecordingRunner(const SubtaskOutcome('done', {}, true)).call,
        approvals: RecordingApprovals(),
        ledger: BudgetLedger(parent().budget),
      );

      final specs = registry.snapshot('test').specs;
      expect(specs, hasLength(1));
      expect(specs.single.llmName, 'task__spawn');
      expect(specs.single.name, 'task.spawn');
    });
  });

  group('BudgetLedger', () {
    test('reserve subtracts and clamps', () {
      final ledger = BudgetLedger(
        Budget(100, 10_000, const Duration(hours: 1), 2_048),
      );

      final first = ledger.reserve(
        Budget(40, 4_000, const Duration(minutes: 20), 1_024),
      );
      expect(first.maxSteps, 40);
      expect(ledger.remaining.maxSteps, 60);

      final second = ledger.reserve(
        Budget(80, 8_000, const Duration(minutes: 40), 2_048),
      );
      // Clamped to what is left.
      expect(second.maxSteps, 60);
      expect(ledger.remaining.maxSteps, 0);
      expect(ledger.remaining.maxTokens, 0);
    });
  });
}

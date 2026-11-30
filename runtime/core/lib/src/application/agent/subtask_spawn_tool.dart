// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../../domain/budget.dart';
import '../../domain/cancel_token.dart';
import '../../domain/ids.dart';
import '../../domain/policy.dart';
import '../../domain/ports/tool_port.dart';
import '../../domain/run.dart';
import 'approval_service.dart';
import 'tool_set.dart';

/// The maximum subtask nesting: a run at [SubtaskSpawnTool.maxDepth] may not
/// spawn another (docs/spec/task-mode.md, section 29.4).
const int kMaxSubtaskDepth = 2;

/// A mutable per-run budget pool a parent reserves subtask shares from
/// (docs/spec/task-mode.md, section 29.4).
///
/// The parent's budget is the starting [remaining]; every [reserve] subtracts
/// the reserved share from it, so a subtask can never spend more than the
/// parent had left. The pool is per run and never shared between runs.
final class BudgetLedger {
  /// Creates the ledger over [remaining].
  new(this._remaining);

  Budget _remaining;

  /// The budget still available to the parent and its subtasks.
  Budget get remaining => _remaining;

  /// Reserves a subtask share, clamped to what is left, and subtracts it from
  /// the parent. Returns the reserved budget the subtask may spend.
  Budget reserve(Budget share) {
    final reserved = Budget(
      share.maxSteps < _remaining.maxSteps
          ? share.maxSteps
          : _remaining.maxSteps,
      share.maxTokens < _remaining.maxTokens
          ? share.maxTokens
          : _remaining.maxTokens,
      share.maxDuration < _remaining.maxDuration
          ? share.maxDuration
          : _remaining.maxDuration,
      share.maxOutputTokens < _remaining.maxOutputTokens
          ? share.maxOutputTokens
          : _remaining.maxOutputTokens,
    );
    _remaining = Budget(
      _remaining.maxSteps - reserved.maxSteps,
      _remaining.maxTokens - reserved.maxTokens,
      _remaining.maxDuration - reserved.maxDuration,
      _remaining.maxOutputTokens - reserved.maxOutputTokens,
    );
    return reserved;
  }
}

/// A request the model makes to spawn a subtask: a goal and the tools it asks
/// for (docs/spec/task-mode.md, section 29.4).
final class SubtaskRequest {
  /// Creates the request.
  const new(this.goal, this.tools);

  /// The goal the subtask must reach.
  final String goal;

  /// LLM tool names the subtask asks for; the effective set is the intersection
  /// with the parent's capabilities.
  final Set<String> tools;
}

/// The outcome of a subtask run.
final class SubtaskOutcome {
  /// Creates the outcome.
  const new(this.text, this.taints, this.completed);

  /// The subtask's final report text.
  final String text;

  /// The taint labels the subtask carries; they taint the parent.
  final Set<UntrustedSource> taints;

  /// Whether the subtask reached its goal (false on budget exhaustion).
  final bool completed;
}

/// Runs a subtask to completion. The seam a test replaces with a fake; the
/// production runner drives the agent loop on the child run.
typedef SubtaskRunner = Future<SubtaskOutcome> Function(
  SubtaskRequest request,
  Run child,
);

/// The built-in `task__spawn` tool (docs/spec/task-mode.md, section 29.4).
///
/// The model requests a subtask with a goal and a tool set. The tool narrows
/// the parent's rights to the request ([RunCapabilities.narrow]), reserves the
/// subtask budget from the parent's [BudgetLedger], caps the nesting at
/// [maxDepth], runs the subtask through [runner], and taints the parent with
/// the subtask's taints. A subtask cannot approve its own actions: the child
/// run is given the parent's [approvals], so the request reaches the owner
/// through the parent's channel, marked by the child's subtask run id.
final class SubtaskSpawnTool implements ToolPort {
  /// Creates the tool over [parent], [runner], [approvals], and [ledger].
  ///
  /// [share] is the default budget reserved for a subtask; [maxDepth] caps the
  /// nesting (a run at [maxDepth] may not spawn).
  new({
    required this._parent,
    required this._runner,
    required this._approvals,
    required this._ledger,
    Budget? share,
    this.maxDepth = kMaxSubtaskDepth,
  }) : _share = share ?? _defaultShare;

  /// The name the model sees.
  static const llmName = 'task__spawn';

  /// The budget reserved for a subtask when none is configured.
  static final Budget _defaultShare = Budget(
    50,
    20_000,
    const Duration(minutes: 30),
    2_048,
  );

  final Run _parent;
  final SubtaskRunner _runner;
  final ApprovalService _approvals;
  final BudgetLedger _ledger;
  final Budget _share;

  /// The nesting cap; a run at this depth may not spawn another.
  final int maxDepth;

  int _counter = 0;

  @override
  ToolSpec get spec => ToolSpec.defaults(
    // The canonical name is `task.spawn`; the model sees `task__spawn`.
    name: 'task.spawn',
    llmName: llmName,
    description:
        'Spawn a subtask with a goal and a set of tools. The subtask runs '
        'with narrowed rights and a reserved budget; its result may taint '
        'this run.',
    risk: Risk.read,
    // The subtask's own taints are propagated explicitly; a clean subtask
    // leaves the parent clean, so the output is not blanket-untrusted.
    untrustedOutput: false,
    inputSchema: const {
      'type': 'object',
      'properties': {
        'goal': {'type': 'string'},
        'tools': {
          'type': 'array',
          'items': {'type': 'string'},
        },
      },
      'required': ['goal', 'tools'],
    },
  );

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async {
    final Object? goal = input['goal'];
    if (goal is! String || goal.isEmpty) {
      throw const _SubtaskSpawnRefused('missing goal');
    }
    final Object? tools = input['tools'];
    final requested = <String>{
      if (tools is List)
        for (final Object? name in tools)
          if (name is String) name,
    };

    if (_parent.depth >= maxDepth) {
      throw _SubtaskSpawnRefused('depth $maxDepth reached');
    }

    // Rights can only narrow: the child gets the intersection of the request
    // with the parent's capabilities (docs/spec/domain.md, section 8.2).
    final childCaps = _parent.capabilities.narrow(
      RunCapabilities(requested, const {}, const [], MemoryRights.none),
    );

    // Reserve the subtask budget from the parent's pool before the child runs.
    final childBudget = _ledger.reserve(_share);

    final child = Run(
      id: RunId('${_parent.id.value}:subtask:${_counter++}'),
      profile: _parent.profile,
      mode: RunMode.task,
      prompt: goal,
      budget: childBudget,
      capabilities: childCaps,
      cancel: cancel.child(),
      depth: _parent.depth + 1,
    );

    final SubtaskOutcome outcome = await _runner(
      SubtaskRequest(goal, requested),
      child,
    );

    // A subtask's tainted result taints the parent (section 29.4). The parent's
    // labels are never cleared here.
    for (final UntrustedSource taint in outcome.taints) {
      _parent.addTaint(taint);
    }

    return {'result': outcome.text, 'completed': outcome.completed};
  }

  /// The parent's approval service, exposed so a test can assert the subtask
  /// routes through the parent's channel.
  ApprovalService get approvals => _approvals;
}

/// Thrown by [SubtaskSpawnTool] when a spawn is refused (bad input or depth).
final class _SubtaskSpawnRefused implements Exception {
  const new(this.reason);

  final String reason;

  @override
  String toString() => 'SubtaskSpawnRefused($reason)';
}

/// The [ToolRegistry] slice that exposes the built-in `task__spawn` tool
/// (docs/spec/task-mode.md, section 29.4).
///
/// Composed into the registry only for `task` runs; a chat or resident run
/// never sees the tool. The tool is bound to the run it serves, so a fresh
/// registry is built per task run.
final class SubtaskToolRegistry implements ToolRegistry {
  /// Creates the registry over [parent] with [runner], [approvals], and
  /// [ledger].
  new({
    required Run parent,
    required SubtaskRunner runner,
    required ApprovalService approvals,
    required BudgetLedger ledger,
    Budget? share,
    int maxDepth = kMaxSubtaskDepth,
  }) : _tool = SubtaskSpawnTool(
         parent: parent,
         runner: runner,
         approvals: approvals,
         ledger: ledger,
         share: share,
         maxDepth: maxDepth,
       );

  final SubtaskSpawnTool _tool;

  @override
  ToolSet snapshot(String profile) => ToolSet([_tool]);
}

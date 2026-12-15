// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:math';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../domain/cancel_token.dart';
import '../domain/ids.dart';
import '../domain/invocation.dart';
import '../domain/messages.dart';
import '../domain/pause_signal.dart';
import '../domain/ports/journal_port.dart';
import '../domain/run.dart';
import '../domain/run_state.dart';
import 'agent/agent_deps.dart';
import 'agent/agent_loop.dart';
import 'agent/approval_service.dart';
import 'agent/composite_tool_registry.dart';
import 'agent/context_compaction.dart';
import 'agent/run_result.dart';
import 'agent/subtask_spawn_tool.dart';
import 'agent/tool_set.dart';
import 'agent/untrusted_wrap.dart';
import 'approval/approval_decision_sink.dart';
import 'approval/approval_outcome.dart';
import 'approval/channel_approval_service.dart';
import 'approval/serial_queue.dart';
import 'approvals_bloc.dart';
import 'run_bloc.dart';
import 'state_publisher.dart';

/// Creates the [RunBloc] for one run. Injectable for tests.
typedef RunBlocFactory = RunBloc Function(RunId runId);

/// Binds the agent loop to [RunBloc] and publishes run state
/// (docs/spec/domain.md, sections 8.10 and 8.11).
///
/// This is the single place where run and approval bloc changes become
/// serializable [AgentEvent]s. Extensions receive the same events through
/// [StatePublisher]; they never receive bloc objects.
///
/// Every event follows the bloc state it describes: the service settles the
/// bloc to `running` before it publishes `RunStarted`, and to the terminal
/// state before it publishes `RunFinished`, so a subscriber never observes an
/// event whose transition has not happened yet.
///
/// Transcript persistence is **not** implemented here and is a documented seam
/// (docs/spec/open-questions.md Q15, referring to section 15.6 of
/// docs/spec/storage.md). The loop owns the mutable message list, while
/// [JournalingLlm] sees only the messages of one call and the journal stores no
/// prompt or reply text. This service therefore opens no transcripts box and
/// does not fake one; until that box lands, a run's messages live only inside
/// the loop.
final class RunService {
  /// Creates the service.
  ///
  /// [deps] hands out the agent-loop collaborators for one run and decorates
  /// the model provider with [JournalingLlm]; [publisher] carries the events
  /// to subscribers; [blocFactory] creates the per-run bloc and is injectable
  /// for tests; [approvalsBloc] mirrors every pending approval so a client can
  /// list what is waiting.
  // The named parameters (`deps:`, `publisher:`, ...) are public, so they
  // cannot be initializing formals.
  new({
    required AgentDepsFactory deps,
    required StatePublisher publisher,
    required ApprovalsBloc approvalsBloc,
    required ApprovalDecisionSink decisionSink,
    RunBlocFactory? blocFactory,
    // ignore: prefer_initializing_formals
  }) : _deps = deps,
       // ignore: prefer_initializing_formals
       _publisher = publisher,
       // ignore: prefer_initializing_formals
       _approvalsBloc = approvalsBloc,
       // ignore: prefer_initializing_formals
       _decisionSink = decisionSink,
       _blocFactory = blocFactory ?? _newRunBloc;

  /// Hands out the agent-loop collaborators for one run.
  final AgentDepsFactory _deps;

  /// The channel extensions and clients observe.
  final StatePublisher _publisher;

  /// The bloc that mirrors the approvals that are still pending
  /// (docs/spec/domain.md, section 8.10).
  ///
  /// Long-lived and therefore registered in the container; closing it at
  /// daemon shutdown is M4, so nothing here closes it.
  final ApprovalsBloc _approvalsBloc;

  /// The shared sink the HTTP resource delivers API decisions through
  /// (docs/plan/M9.md Step 7).
  final ApprovalDecisionSink _decisionSink;

  /// Creates the bloc of one run.
  final RunBlocFactory _blocFactory;

  /// Runs [run] to one of the loop outcomes
  /// (docs/spec/domain.md, section 9; docs/spec/task-mode.md, section 29.3).
  ///
  /// Publishes `run.started` and, unless the run was paused, the terminal
  /// `run.finished`, then closes the bloc. A cancellation exception and every
  /// other error are rethrown after the bloc reached its terminal state; a
  /// loop outcome is never turned into an exception.
  ///
  /// [pause] is the pause signal: when it is set at a step boundary the loop
  /// returns [RunPaused], the bloc settles to `paused`, and no `run.finished`
  /// is written, so the run stays resumable. The owner sets it through
  /// `pauseRun`; a timed-out task approval sets it too (section 8.8 of
  /// docs/spec/domain.md). [initialMessages] replaces the built base context
  /// and [initialRecorded] seeds the compactable transcript tail; a resume
  /// passes the pieces rebuilt from the transcript so the loop continues from
  /// the last completed step (ADR-0031). [boundary] reuses the boundary a
  /// resume built its base context with, so the seeded untrusted blocks and
  /// the resumed run's tool output share one nonce; a fresh run leaves it
  /// `null` and [AgentDepsFactory.forRun] generates one.
  Future<RunResult> run(
    Run run, {
    PauseSignal? pause,
    List<Message>? initialMessages,
    List<CompactionEntry>? initialRecorded,
    UntrustedBoundary? boundary,
  }) async {
    final bloc = _blocFactory(run.id);
    // A cryptographically random token unique to this execution and stable for
    // its lifetime. A random token (not a per-service counter) stays different
    // and unguessable after a daemon restart, so a resumed run's approvals
    // cannot collide with a pre-restart id in the journal or the decision sink.
    final execution = _newExecutionToken();
    final approvals = _RunApprovalBridge(
      inner: _deps.approvals,
      bloc: bloc,
      approvalsBloc: _approvalsBloc,
      decisionSink: _decisionSink,
      journal: _deps.journal,
      publisher: _publisher,
      runId: run.id,
      execution: execution,
      queue: SerialQueue(),
      pause: pause,
    );
    // One ledger per task run, shared by the `task__spawn` slice and the loop:
    // a subtask reservation must lower what the parent loop may still spend
    // (docs/spec/task-mode.md, section 29.4). A chat or resident run gets none.
    final BudgetLedger? ledger = run.mode == RunMode.task
        ? BudgetLedger(run.budget)
        : null;
    final deps = _deps.forRun(
      run.id,
      approvals: approvals,
      registry: _registryFor(run, approvals, ledger, pause),
      budget: ledger,
      pause: pause,
      boundary: boundary,
    );

    // The error that is on its way out of `run`. A `bloc.close` failure must
    // never replace it (see the `finally` below).
    Object? failure;

    try {
      bloc.add(const RunStartedEvent());
      await _settle(bloc, RunState.running);
      // The lifecycle record is written and flushed first: the `seq` it
      // returns is the position the event is published with, so a replay from
      // the journal can reproduce it (docs/spec/api.md, section 16.4).
      final seq = await _deps.journal.runStarted(run.id, run.profile);
      _publisher.publish(
        StateTopic.runs,
        RunStarted(
          at: DateTime.now().toUtc(),
          seq: seq,
          runId: run.id.value,
          profile: run.profile,
        ),
      );

      // Cancellation and every other error leave through the same path: the
      // journal is projected, the bloc reaches its terminal state, and the
      // error is rethrown unchanged with its original stack trace.
      try {
        final result = await runAgent(
          run,
          deps,
          initialMessages: initialMessages,
          initialRecorded: initialRecorded,
        );
        switch (result) {
          case RunPaused():
            // A pause is not terminal: the bloc settles to `paused` and no
            // `run.finished` is written, so the registry keeps the run
            // resumable (docs/spec/task-mode.md, section 29.3).
            await _pause(bloc, run, deps);
          case RunCompleted():
          case RunBudgetExceeded():
            await _succeed(bloc, run, deps, result);
        }
        return result;
      } on RunCancelledException catch (error, stackTrace) {
        failure = error;
        await _stop(bloc, run, deps, approvals, RunState.cancelled);
        Error.throwWithStackTrace(error, stackTrace);
      } catch (error, stackTrace) {
        failure = error;
        await _stop(bloc, run, deps, approvals, RunState.failed);
        Error.throwWithStackTrace(error, stackTrace);
      }
    } finally {
      try {
        await bloc.close();
      } catch (error, stackTrace) {
        // The bloc is terminal either way. When an error is already
        // propagating, a failing close must not replace it, so it is
        // swallowed; without one the close error is the failure to report.
        if (failure == null) Error.throwWithStackTrace(error, stackTrace);
      }
    }
  }

  /// Projects the journal, records the steps, and pauses the run.
  ///
  /// A pause is not terminal: the steps completed so far are recorded, the bloc
  /// settles to `paused`, and no `run.finished` is written, so the registry
  /// keeps the run resumable (docs/spec/task-mode.md, section 29.3).
  Future<void> _pause(RunBloc bloc, Run run, AgentDeps deps) async {
    await _recordSteps(bloc, deps.journal, run.id);
    bloc.add(const RunPausedEvent());
    await _settle(bloc, RunState.paused);
  }

  /// Resumes a paused [run] from the transcript
  /// (docs/spec/task-mode.md, section 29.3).
  ///
  /// The context is rebuilt from the transcript, not from process memory, and
  /// the loop continues from the last completed step. The previous compaction
  /// summary is passed as a recorded item with its covered range, so a later
  /// compaction extends it instead of dropping the earlier history (ADR-0031).
  /// [pause] is a fresh, cleared signal so the resumed run is not paused again
  /// on its first step.
  Future<RunResult> resume(Run run, {PauseSignal? pause}) async {
    // The boundary is not journalled (ADR-0017), so a resume generates one and
    // uses it for both the rebuilt base context and the resumed run.
    final boundary = UntrustedBoundary.generate();
    final state = await _deps.resumedState(run, boundary: boundary);
    return await this.run(
      run,
      pause: pause,
      initialMessages: state.base,
      initialRecorded: state.recorded,
      boundary: boundary,
    );
  }

  /// Rebuilds the opening messages of [run] from the transcript
  /// (docs/spec/task-mode.md, section 29.3).
  ///
  /// Replaying the same transcript yields the same list; a test compares two
  /// calls to prove the determinism section 29.3 requires.
  Future<List<Message>> rebuildContext(Run run) => _deps.resumedContext(run);

  /// Projects the journal, records the steps, and completes the run.
  Future<void> _succeed(
    RunBloc bloc,
    Run run,
    AgentDeps deps,
    RunResult result,
  ) async {
    await _recordSteps(bloc, deps.journal, run.id);

    final RunState runState;
    final String? resultText;
    switch (result) {
      case RunCompleted(:final text):
        runState = RunState.completed;
        resultText = text;
        bloc.add(const RunCompletedEvent());
      case RunBudgetExceeded():
        runState = RunState.budgetExceeded;
        resultText = null;
        bloc.add(const RunBudgetExceededEvent());
      case RunPaused():
        // `run` routes a paused outcome to `_pause`, never here; the case is
        // present only to keep the switch exhaustive.
        throw StateError('a paused run is not completed');
    }
    await _settle(bloc, runState);
    final seq = await _journalFinished(deps.journal, run, runState, resultText);
    _publishFinished(run, runState, resultText, seq);
  }

  /// Projects the journal and stops the run in [runState].
  ///
  /// Used for cancellation and for failure; the steps completed before the
  /// stop are still recorded, so the bloc shows how far the run got.
  ///
  /// A stop settles to the terminal state directly and never waits for
  /// `running`: the loop can be interrupted while an approval is outstanding,
  /// and `waitingApproval` has no outgoing step transition. `cancel` is valid
  /// from `waitingApproval`; `fail` is not, so an outstanding approval is
  /// denied first.
  ///
  /// The deny is owned by [approvals], which tracks whether a request is still
  /// outstanding. Consulting that synchronous flag instead of the bloc state
  /// removes the microtask-timing guess a `Future.delayed` would need: the
  /// bridge resolves its request and clears the flag before the error reaches
  /// this method, so [RunApprovalBridge.denyPending] finds nothing to deny in
  /// the normal path and only the bridge's single deny is applied. `bloc.add`
  /// only queues, but the bloc's transformer is `sequential` (see
  /// [applyBlocDefaults]), so events are applied in the order they are added;
  /// the request and the bridge's deny are therefore applied before the
  /// terminal event below without waiting for the bloc to drain.
  Future<void> _stop(
    RunBloc bloc,
    Run run,
    AgentDeps deps,
    _RunApprovalBridge approvals,
    RunState runState,
  ) async {
    await _recordSteps(bloc, deps.journal, run.id);

    // A cancellation is valid from `waitingApproval` and needs no deny; a
    // failure is not, so deny an approval that is still outstanding (its own
    // resolution was abandoned when the run stopped).
    //
    // Failed-path reachability: the loop runs a turn's calls with
    // `Future.wait`, which rejects only once every call has completed. A call
    // that fails therefore leaves its own approval already resolved by the
    // bridge (which clears the pending flag), and a call still waiting on its
    // approval keeps `Future.wait` pending, so the run cannot reach this
    // `failed` stop while a request is genuinely outstanding. This `await` is
    // the defensive net for that invariant (and for any future change that
    // stops a run out of band); today `denyPending` finds nothing to deny
    // here. If a test ever needs to exercise the pending branch directly, it
    // must drive `_RunApprovalBridge` in isolation, not a full `run`.
    if (runState != RunState.cancelled) {
      // Awaited: the cancel reason reaches the journal before the terminal
      // state below and before the caller closes anything.
      await approvals.denyPending();
    }
    bloc.add(switch (runState) {
      RunState.cancelled => const RunCancelledEvent(),
      _ => const RunFailedEvent(),
    });
    await _settle(bloc, runState);
    final seq = await _journalFinished(deps.journal, run, runState, null);
    _publishFinished(run, runState, null, seq);
  }

  /// Adds one [RunStepDoneEvent] per projected step of [runId].
  ///
  /// The steps are recorded without settling the bloc: the caller decides
  /// whether the run returns to `running` or goes to a terminal state.
  Future<void> _recordSteps(
    RunBloc bloc,
    JournalPort journal,
    RunId runId,
  ) async {
    // The journal is a projection, never a gate: a read failure must not
    // change the outcome the loop already produced.
    final steps = await _project(journal, runId);
    for (var step = 0; step < steps; step++) {
      bloc.add(const RunStepDoneEvent());
    }
  }

  /// Publishes the terminal `run.finished` event for [run].
  ///
  /// [seq] is the `seq` of the run-lifecycle record written before the
  /// publish, or `null` when that write failed (see [_journalFinished]).
  void _publishFinished(Run run, RunState state, String? result, int? seq) {
    _publisher.publish(
      StateTopic.runs,
      RunFinished(
        at: DateTime.now().toUtc(),
        seq: seq,
        runId: run.id.value,
        state: state.name,
        result: result,
      ),
    );
  }

  /// Writes the run-finished lifecycle record and returns its `seq`.
  ///
  /// A journal failure returns `null` instead of throwing: the run outcome is
  /// already decided, and a lost lifecycle record must not replace it — the
  /// same rule the approval bridge applies to a resolution write. The event is
  /// then published with `seq: null`, the documented degraded case.
  Future<int?> _journalFinished(
    JournalPort journal,
    Run run,
    RunState state,
    String? result,
  ) async {
    try {
      return await journal.runFinished(run.id, state.name, result);
    } catch (_) {
      return null;
    }
  }

  /// Longest wait for a bloc state. A bloc that never reaches the expected
  /// state must not hang the run; the caller then proceeds with the state the
  /// bloc is actually in.
  static const Duration _settleTimeout = Duration(seconds: 5);

  /// Waits until the bloc reached [expected], or returns at once when it
  /// already did.
  ///
  /// A closed bloc returns its last state, a stream that closes without
  /// reaching [expected] returns through `orElse`, and [_settleTimeout]
  /// bounds the wait. None of these is an error: the run outcome is already
  /// decided by the loop, and the bloc state is only reported.
  static Future<void> _settle(RunBloc bloc, RunState expected) async {
    if (bloc.isClosed || bloc.state.runState == expected) return;
    await bloc.stream
        .firstWhere(
          (state) => state.runState == expected,
          orElse: () => bloc.state,
        )
        .timeout(_settleTimeout, onTimeout: () => bloc.state);
  }

  /// Projects the journal records of [runId] into the step count.
  ///
  /// `steps` counts only model calls that succeeded: a failed or still-started
  /// call, and every tool invocation, leaves the count unchanged. The
  /// run-lifecycle records are not projected: the terminal `seq` comes from
  /// the `runFinished` record itself
  /// (docs/adr/0021-run-lifecycle-journal-record.md).
  ///
  /// A journal read failure returns `0` on purpose: the loop already produced
  /// its outcome, and a lost step count is preferable to turning a finished run
  /// into a failure. This fallback is deliberate and is the documented
  /// behavior of the seam, not an oversight.
  Future<int> _project(JournalPort journal, RunId runId) async {
    try {
      final calls = await journal.modelCallsForRun(runId);
      // Both record kinds form the run timeline, so a failure reading either
      // falls back to the empty projection (docs/spec/storage.md, 15.3).
      await journal.forRun(runId);
      return calls
          .where((call) => call.status == InvocationStatus.succeeded)
          .length;
    } catch (_) {
      // Documented fallback: see the doc comment.
      return 0;
    }
  }

  static RunBloc _newRunBloc(RunId runId) => RunBloc(runId: runId);

  /// Cryptographically random source for the per-execution token.
  static final Random _tokenRandom = Random.secure();

  /// Returns a new execution token.
  ///
  /// The approval id is `runId:token:counter`, so the token must be stable for
  /// one execution but differ from every other execution, including after a
  /// restart. A secure random token is both; a wall-clock stamp is guessable and
  /// a per-service counter restarts at zero.
  static String _newExecutionToken() {
    final high = _tokenRandom
        .nextInt(1 << 32)
        .toRadixString(16)
        .padLeft(8, '0');
    final low = _tokenRandom.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '$high$low';
  }

  /// The tool registry for [run]: the base registry, plus the built-in
  /// `task__spawn` slice for a `task` run (docs/spec/task-mode.md, section
  /// 29.4). A chat or resident run gets the base registry unchanged, so the
  /// tool is never offered outside a task.
  ///
  /// [ledger] is the run's shared budget pool; the same instance is given to
  /// the agent loop, so a subtask reservation is visible to both.
  ///
  /// [pause] is the parent run's pause signal, threaded into the subtask
  /// runner so pausing the parent also stops a running subtask (section 29.3).
  ToolRegistry _registryFor(
    Run run,
    ApprovalService approvals,
    BudgetLedger? ledger,
    PauseSignal? pause,
  ) {
    if (run.mode != RunMode.task) return _deps.registry;
    return CompositeToolRegistry([
      _deps.registry,
      SubtaskToolRegistry(
        parent: run,
        runner: _subtaskRunner(approvals, pause),
        approvals: approvals,
        ledger: ledger!,
      ),
    ]);
  }

  /// Builds the production [SubtaskRunner]: it drives the agent loop on the
  /// child run with the parent's approval channel, so a subtask's approval
  /// request reaches the owner through the parent (section 29.4). The child
  /// gets its own `task__spawn` slice, so nesting works up to the depth cap.
  ///
  /// [pause] is the owning run's pause signal. A subtask shares it, so a pause
  /// requested while the subtask runs is observed at the subtask's next step
  /// boundary; the subtask then returns a paused outcome, and the parent pauses
  /// at its own next boundary (section 29.3).
  SubtaskRunner _subtaskRunner(ApprovalService approvals, PauseSignal? pause) {
    return (SubtaskRequest request, Run child) async {
      // The child's own ledger, shared by its `task__spawn` slice and its loop,
      // so a nested subtask reservation lowers the child's remaining budget too
      // (docs/spec/task-mode.md, section 29.4).
      final BudgetLedger ledger = BudgetLedger(child.budget);
      final registry = CompositeToolRegistry([
        _deps.registry,
        SubtaskToolRegistry(
          parent: child,
          runner: _subtaskRunner(approvals, pause),
          approvals: approvals,
          ledger: ledger,
        ),
      ]);
      final deps = _deps.forRun(
        child.id,
        approvals: approvals,
        registry: registry,
        budget: ledger,
        pause: pause,
      );
      final RunResult result = await runAgent(child, deps);
      return switch (result) {
        RunCompleted(:final text) => SubtaskOutcome(
          text,
          Set.of(child.taints),
          true,
        ),
        // A subtask shares the parent's pause signal, so it can pause at its
        // own step boundary; it reports the goal as not reached and the parent
        // pauses at its next boundary.
        RunBudgetExceeded() ||
        RunPaused() => SubtaskOutcome('', Set.of(child.taints), false),
      };
    };
  }
}

/// Bridges an approval request to [RunBloc], [ApprovalsBloc], the journal,
/// and [StatePublisher] (docs/spec/domain.md, sections 8.8, 8.10, 8.11).
///
/// The agent loop asks the owner through this bridge instead of the factory's
/// base [ApprovalService]: one approval id is generated per ask, the request is
/// written to the journal *before* the owner is prompted (invariant 5), the
/// run bloc moves to `waitingApproval` and back, and the request and the
/// decision are published on [StateTopic.approvals]. The inner service stays
/// the only component that talks to the owner.
///
/// The decision is journalled with the reason the inner service reported: a
/// [ReasonedApprovalService] (the channel-backed `ChannelApprovalService`)
/// distinguishes a timeout and a broken channel, while a plain
/// [ApprovalService] answers a boolean and is journalled as `refused`.
///
/// A timeout of the top-level task run requests that run's pause signal, so
/// the run pauses instead of continuing (docs/spec/domain.md, section 8.8).
///
/// Serialization (docs/spec/open-questions.md Q17): the agent loop runs a
/// turn's tool calls with `Future.wait`, so two calls that both need approval
/// would start two concurrent [ask]s. Every ask therefore runs inside one
/// per-run [SerialQueue]: the second request is journalled, published, and
/// asked only after the first one has been resolved, so `RunBloc` never sees a
/// second `RunRequestApprovalEvent` while one is still pending.
final class _RunApprovalBridge implements ApprovalService {
  /// Creates the bridge for [runId] that delegates to [inner].
  new({
    required ApprovalService inner,
    required RunBloc bloc,
    required ApprovalsBloc approvalsBloc,
    required ApprovalDecisionSink decisionSink,
    required JournalPort journal,
    required StatePublisher publisher,
    required RunId runId,
    required String execution,
    required SerialQueue queue,
    PauseSignal? pause,
    // ignore: prefer_initializing_formals
  }) : _inner = inner,
       // ignore: prefer_initializing_formals
       _bloc = bloc,
       // ignore: prefer_initializing_formals
       _approvalsBloc = approvalsBloc,
       // ignore: prefer_initializing_formals
       _decisionSink = decisionSink,
       // ignore: prefer_initializing_formals
       _journal = journal,
       // ignore: prefer_initializing_formals
       _publisher = publisher,
       // ignore: prefer_initializing_formals
       _runId = runId,
       // ignore: prefer_initializing_formals
       _execution = execution,
       // ignore: prefer_initializing_formals
       _queue = queue,
       // ignore: prefer_initializing_formals
       _pause = pause;

  /// The base approval service the request is delegated to.
  final ApprovalService _inner;

  /// The bloc that moves to `waitingApproval` and back.
  final RunBloc _bloc;

  /// The bloc that mirrors the pending approval to clients.
  final ApprovalsBloc _approvalsBloc;

  /// The shared sink the HTTP resource delivers decisions through.
  final ApprovalDecisionSink _decisionSink;

  /// The journal the request and the decision are written to.
  final JournalPort _journal;

  /// The channel the request and the decision are published on.
  final StatePublisher _publisher;

  /// The run the approval belongs to.
  final RunId _runId;

  /// The execution token of [_runId] this bridge serves; see [RunService.run].
  final String _execution;

  /// The per-run queue that serializes the asks.
  final SerialQueue _queue;

  /// The top-level run's pause signal, or `null` when the run is not pausable.
  ///
  /// A subtask shares this bridge but runs with a different [Run] id, so the
  /// signal is only requested for the top-level task run (see [_ask]).
  final PauseSignal? _pause;

  /// Counter behind the generated approval ids.
  int _counter = 0;

  /// Whether the top-level task run already timed out an approval.
  ///
  /// A top-level task approval timeout requests one pause. The turn's remaining
  /// asks would otherwise each wait their own 24 h before the run pauses, so
  /// once one times out every later ask returns denied immediately. Only the
  /// top-level task run latches this: a chat or resident timeout and a subtask
  /// timeout are single-ask denials (see [_timeout]).
  bool _timedOut = false;

  /// Completes when a top-level task ask times out, so an ask already in
  /// flight is abandoned instead of waiting for its own timeout.
  final Completer<void> _abort = Completer<void>();

  /// Whether the pause signal was already requested, so it is requested once.
  bool _pauseRequested = false;

  /// The request that is still outstanding, or `null` when none is.
  ///
  /// Set when the bloc is asked to wait and cleared synchronously when the
  /// bridge resolves the request, so it is a reliable, microtask-independent
  /// answer to "is an approval outstanding?". Because approvals are serialized
  /// (Q17), at most one request is ever in flight per run.
  ApprovalId? _pending;

  /// Whether an approval request is still outstanding.
  bool get hasPendingApproval => _pending != null;

  /// Denies the outstanding approval, if any, and reports whether it did.
  ///
  /// The run service calls this when a run stops with a failure while an
  /// approval is still outstanding (its own resolution was abandoned). The
  /// flag is cleared first, so a later resolution of the same request adds no
  /// second deny: there is exactly one deny per approval request.
  ///
  /// The resolution is awaited, not fired and forgotten, so the cancel reason
  /// is durable in the journal before the run reaches its terminal state
  /// (invariant 5). A journal failure is swallowed, as in [_journalApprovalResolved]:
  /// a lost audit record must not mask the error that stopped the run.
  Future<bool> denyPending() async {
    final ApprovalId? id = _pending;
    if (id == null) return false;
    _pending = null;
    _decisionSink.abandon(id);
    _bloc.add(const RunApprovalDeniedEvent());
    _approvalsBloc.add(ApprovalDecidedEvent(id, granted: false));
    await _journalApprovalResolved(id, false, 'cancelled');
    return true;
  }

  /// Clears the pending flag and reports whether a request was outstanding.
  bool _takePending() {
    final bool hadPending = _pending != null;
    _pending = null;
    return hadPending;
  }

  /// How often a pending approval checks the run's cancellation token.
  ///
  /// [CancelToken] has no change notification, so a request that waits on the
  /// owner is polled. The interval is short compared with any human answer
  /// time and only bounds how quickly a cancelled run leaves
  /// `waitingApproval`.
  static const Duration _cancelPollInterval = Duration(milliseconds: 10);

  @override
  Future<bool> ask(Run run, ToolSpec tool, Map<String, Object?> input) {
    // Serialized per run (Q17): the second ask of a turn starts only after the
    // first one has been resolved, so `RunBloc` holds one pending approval.
    return _queue.add(() => _ask(run, tool, input));
  }

  /// The body of one serialized ask.
  Future<bool> _ask(Run run, ToolSpec tool, Map<String, Object?> input) async {
    run.cancel.throwIfCancelled();
    // A timeout of the top-level task run already asked it to pause, so a later
    // tool call of the same turn is denied without another 24 h wait. Chat,
    // resident, and subtask timeouts do not latch this (see [_timeout]).
    if (_timedOut) return false;
    final id = ApprovalId('${_runId.value}:$_execution:${_counter++}');
    final deadline = DateTime.now().toUtc().add(_timeoutFor(run.mode));
    // The request, the delegation, and the decision share one guarded region:
    // a failure in any of them must first move the bloc out of
    // `waitingApproval`, or the service's `RunFailedEvent` would be an invalid
    // transition and mask the original error.
    try {
      // Invariant 5: the record reaches the disk before the owner is prompted.
      final seq = await _journal.approvalRequested(
        _runId,
        id,
        tool.llmName,
        deadline,
      );

      _pending = id;
      // Register before the request is published, so an API decision that
      // arrives the moment the approval is listed is delivered, not lost. The
      // registration carries the asking run: a subtask has its own id, and the
      // API channel matches its prompt exactly.
      final sinkDecision = _decisionSink.register(id, runId: run.id);
      _bloc.add(RunRequestApprovalEvent(id));
      _approvalsBloc.add(
        ApprovalRequestedEvent(
          PendingApproval(
            id,
            _runId,
            tool.llmName,
            Map<String, Object?>.of(input),
            deadline,
          ),
        ),
      );
      // The `seq` is the position of the lifecycle record written above, so a
      // replay from the journal reproduces this event
      // (docs/spec/api.md, section 16.4).
      _publisher.publish(
        StateTopic.approvals,
        ApprovalRequested(
          at: DateTime.now().toUtc(),
          seq: seq,
          approvalId: id.value,
          runId: _runId.value,
          tool: tool.llmName,
        ),
      );
      final outcome = await _askWithCancellation(
        run,
        () => _decide(run, tool, input, id, sinkDecision),
      );
      // The answer arrived, but a cancel may have won the race while it was in
      // flight. A grant journalled for a run that is already cancelled would
      // claim a side effect that never runs, so the cancellation path wins.
      run.cancel.throwIfCancelled();
      if (outcome == ApprovalOutcome.timeout) _timeout(run);
      final granted = outcome == ApprovalOutcome.granted;
      // Resolve once: if the run stopped while this ask was abandoned, the
      // service already denied the request and cleared the flag, so no second
      // event is added here.
      if (_takePending()) {
        final resolvedSeq = await _journalApprovalResolved(
          id,
          granted,
          outcome.journalReason,
        );
        _bloc.add(
          granted
              ? const RunApprovalGrantedEvent()
              : const RunApprovalDeniedEvent(),
        );
        _approvalsBloc.add(ApprovalDecidedEvent(id, granted: granted));
        _publish(id, granted, resolvedSeq);
      }
      return granted;
    } catch (error) {
      // A denial, a thrown inner service, and a cancelled run all end the same
      // way: deny the outstanding request so the bloc returns to `running`,
      // then rethrow unchanged. A cancellation rethrows
      // [RunCancelledException] so the run stops instead of continuing.
      if (_takePending()) {
        _decisionSink.abandon(id);
        _bloc.add(const RunApprovalDeniedEvent());
        _approvalsBloc.add(ApprovalDecidedEvent(id, granted: false));
        final resolvedSeq = await _journalApprovalResolved(
          id,
          false,
          _cancelledOrError(error),
        );
        try {
          _publish(id, false, resolvedSeq);
        } catch (_) {
          // Keep the original error: a failing decision publish must not mask
          // it.
        }
      }
      rethrow;
    }
  }

  /// The journal reason for a failure that is not a decision: a cancelled run,
  /// or an error the inner service threw.
  static String _cancelledOrError(Object error) =>
      error is RunCancelledException ? 'cancelled' : 'channel_error';

  /// The approval timeout for [mode]: the inner channel's own override when it
  /// has one, so the journalled record and the waiting channel use the same
  /// window and cannot drift.
  Duration _timeoutFor(RunMode mode) => switch (_inner) {
    final ChannelApprovalService channel => channel.timeoutFor(mode),
    _ => approvalTimeoutFor(mode),
  };

  /// Records a timeout of the top-level task run: marks the bridge timed out,
  /// aborts an ask already in flight, and requests that run's pause once.
  ///
  /// Only the top-level task run latches this state. A chat or resident
  /// timeout is a refusal of that ask that lets the run continue, so a later
  /// approval in the same execution still prompts normally. A subtask receives
  /// the parent's pause signal, but a subtask carries its own run id, so the
  /// `run.id != _runId` guard stops its timeout from latching the parent's
  /// timeout or requesting the parent's pause; it only denies that one ask
  /// (docs/spec/domain.md, section 8.8).
  void _timeout(Run run) {
    if (run.mode != RunMode.task || run.id != _runId) return;
    _timedOut = true;
    if (!_abort.isCompleted) _abort.complete();
    if (_pauseRequested) return;
    _pauseRequested = true;
    _pause?.request();
  }

  /// Asks [inner] and keeps the reason of the decision.
  ///
  /// A service that implements [ReasonedApprovalService] (the channel-backed
  /// `ChannelApprovalService`) reports why it decided, so a timeout is
  /// journalled as `timeout` and a broken channel as `channel_error`. A plain
  /// [ApprovalService] such as `DenyAllApprovals` answers a boolean only; its
  /// `false` is journalled as `refused`, which is all the interface knows. A
  /// thrown error is never turned into an outcome: it leaves [ask] and reaches
  /// the `catch` below, which resolves the request as `cancelled` or
  /// `channel_error`.
  ///
  /// The inner service and the [ApprovalDecisionSink] race: whichever answers
  /// first wins. An API decision ([sinkDecision]) completes the ask without the
  /// interactive channel, so a run in `waitingApproval` resumes; the abandoned
  /// inner future keeps running and its eventual answer is dropped, exactly as
  /// a timeout abandons a blocking channel read. When the inner service wins,
  /// the sink registration is [ApprovalDecisionSink.abandon]ed so a later API
  /// decision is a conflict, not a delivery to a resolved approval.
  Future<ApprovalOutcome> _decide(
    Run run,
    ToolSpec tool,
    Map<String, Object?> input,
    ApprovalId id,
    Future<bool> sinkDecision,
  ) {
    final inner = _inner;
    final Future<ApprovalOutcome> innerOutcome =
        inner is ReasonedApprovalService
        ? inner.decide(run, tool, input)
        : inner
              .ask(run, tool, input)
              .then(
                (bool granted) =>
                    granted ? ApprovalOutcome.granted : ApprovalOutcome.refused,
              );
    final completer = Completer<ApprovalOutcome>();
    void complete(ApprovalOutcome outcome) {
      if (!completer.isCompleted) completer.complete(outcome);
    }

    unawaited(
      innerOutcome.then(
        (outcome) {
          _decisionSink.abandon(id);
          complete(outcome);
        },
        onError: (Object error, StackTrace stackTrace) {
          _decisionSink.abandon(id);
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      ),
    );
    unawaited(
      sinkDecision.then(
        (bool granted) => complete(
          granted ? ApprovalOutcome.granted : ApprovalOutcome.refused,
        ),
      ),
    );
    // An ask already in flight when another ask of the execution times out is
    // abandoned and denied, so a multi-call step waits one timeout, not one per
    // call. With the serial queue this can only fire for a concurrent ask, but
    // the race keeps the guarantee if the serialization is ever relaxed.
    unawaited(
      _abort.future.then((_) {
        _decisionSink.abandon(id);
        complete(ApprovalOutcome.refused);
      }),
    );
    return completer.future;
  }

  /// Writes the decision and returns the `seq` of its lifecycle record, but
  /// never lets a journal failure mask the error that is already on its way out
  /// of the ask.
  ///
  /// A failed write returns `null`: the run outcome is already decided, and a
  /// lost audit record is preferable to replacing the real error. The caller
  /// then publishes the decision with `seq: null`, the documented degraded
  /// case (docs/adr/0021-run-lifecycle-journal-record.md).
  Future<int?> _journalApprovalResolved(
    ApprovalId id,
    bool granted,
    String reason,
  ) async {
    try {
      return await _journal.approvalResolved(
        id,
        granted: granted,
        reason: reason,
      );
    } catch (_) {
      // The run outcome is already decided; a lost audit record is preferable
      // to replacing the real error.
      return null;
    }
  }

  /// Awaits [ask], but gives up as soon as [run] is cancelled.
  ///
  /// [CancelToken] is a flag without a notification, so the token is polled
  /// while the owner's answer is outstanding. On cancellation the returned
  /// future completes with [RunCancelledException] and the abandoned [ask]
  /// keeps running with its error handled, so nothing is left unawaited.
  ///
  /// [T] is the answer of the inner service: `bool` for a plain
  /// [ApprovalService], [ApprovalOutcome] for a [ReasonedApprovalService].
  Future<T> _askWithCancellation<T>(Run run, Future<T> Function() ask) async {
    final pending = ask();
    final completer = Completer<T>();
    void complete(T value) {
      if (!completer.isCompleted) completer.complete(value);
    }

    void fail(Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }

    unawaited(pending.then(complete, onError: fail));
    final timer = Timer.periodic(_cancelPollInterval, (Timer _) {
      if (run.cancel.isCancelled) {
        fail(const RunCancelledException(), StackTrace.current);
      }
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
    }
  }

  /// Publishes the decision with the `seq` of its lifecycle record, or `null`
  /// when that write failed (see [_journalApprovalResolved]).
  void _publish(ApprovalId id, bool granted, int? seq) => _publisher.publish(
    StateTopic.approvals,
    ApprovalResolved(
      at: DateTime.now().toUtc(),
      seq: seq,
      approvalId: id.value,
      granted: granted,
    ),
  );
}

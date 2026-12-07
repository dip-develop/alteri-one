// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../../domain/ids.dart';
import '../../domain/messages.dart';
import '../../domain/pause_signal.dart';
import '../../domain/policy.dart';
import '../../domain/ports/journal_port.dart';
import '../../domain/ports/llm_port.dart';
import '../../domain/ports/transcript_port.dart';
import '../../domain/run.dart';
import 'agent_config.dart';
import 'approval_service.dart';
import 'context_builder.dart';
import 'context_compaction.dart';
import 'daily_spend_ledger.dart';
import 'journaling_llm.dart';
import 'llm_decorators.dart';
import 'subtask_spawn_tool.dart';
import 'tool_set.dart';
import 'transcript_recorder.dart';
import 'untrusted_wrap.dart';

/// The collaborators of the agent loop (docs/spec/domain.md, section 9).
///
/// Pure carrier: the loop holds no state of its own, so every dependency is
/// passed in here.
final class AgentDeps(
  /// Model provider.
  final LlmPort llm,

  /// Source of the tool snapshot for each step.
  final ToolRegistry registry,

  /// Journal written before every call.
  final JournalPort journal,

  /// The only component that decides whether a tool runs.
  final PolicyGate policy,

  /// Owner decisions for [Decision.ask].
  final ApprovalService approvals,

  /// Per-profile risk overrides.
  final AgentConfig config,

  /// Starting conversation.
  final ContextBuilder context,

  /// The run's untrusted boundary, used to wrap untrusted tool output
  /// (docs/spec/prompts-config.md, section 13.2; ADR-0017).
  final UntrustedBoundary boundary,

  /// Records the run's transcript, or `null` when the run has none
  /// (docs/adr/0029-transcript-ownership.md).
  ///
  /// The loop calls it after appending an assistant turn and after a tool
  /// batch. A `null` recorder (a chat run, or a test) leaves the transcript
  /// seam unused and the loop behaves exactly as before.
  final TranscriptRecorder? transcript, {

  /// The mutable budget pool a `task` run reserves subtask shares from
  /// (docs/spec/task-mode.md, section 29.4), or `null` for a run that spawns
  /// none.
  ///
  /// The loop reads its step and output-token limits from [remaining] instead
  /// of the immutable `run.budget`, so a subtask that reserves its share
  /// lowers what the parent can still spend and the parent stops at
  /// `budgetExceeded` sooner. A `null` ledger leaves the loop on `run.budget`.
  BudgetLedger? budget,

  /// The daemon-wide daily token spending limit the run charges its model
  /// turns to (docs/spec/task-mode.md, section 29.5), or `null` for a run that
  /// is not bound by the daily limit (a chat run in a test, or a daemon with
  /// no `daily` block configured).
  ///
  /// The same instance is shared by every run of the daemon, so the limit is
  /// global; the loop charges each turn's usage and stops at `budgetExceeded`
  /// once the day's spending reaches the limit.
  DailySpendLedger? daily,

  /// The owner's pause signal for this run (docs/spec/task-mode.md,
  /// section 29.3), or `null` for a run that cannot be paused (an unpausable
  /// chat run or a test).
  ///
  /// A subtask receives its parent's signal, so pausing the parent also stops
  /// the subtask at its next step boundary. The loop reads
  /// [PauseSignal.isPaused] at the top of every step and returns a paused
  /// outcome when it is set, so the run stops before the next model call. The
  /// registry owns the signal and flips it from `pauseRun`.
  PauseSignal? pause,

  /// The run's context-compaction policy, or `null` when it does not compact
  /// (docs/spec/storage.md, section 15.7; ADR-0031).
  ///
  /// A `null` policy is the no-op default: the provider reported no context
  /// window, so the loop makes no summary call and writes no record. The
  /// factory builds one only from a reported `contextTokens`.
  CompactionPolicy? compaction,
}) {
  /// The run's mutable budget pool, or `null` when it spawns no subtask.
  final BudgetLedger? budget = budget;

  /// The daemon-wide daily spending ledger, or `null` when the run is not
  /// bound by the daily limit.
  final DailySpendLedger? daily = daily;

  /// The owner's pause signal for this run, or `null` when it cannot be
  /// paused.
  final PauseSignal? pause = pause;

  /// The run's compaction policy, or `null` when it does not compact.
  final CompactionPolicy? compaction = compaction;
}

/// Hands out [AgentDeps] for one run
/// (docs/adr/0012-model-call-journaling.md).
///
/// [LlmPort.complete] carries no [RunId], so the journaling decorator cannot be
/// applied per call. The factory holds the raw provider and the collaborators
/// in the same order as [AgentDeps], and wraps the provider for each run in
/// [forRun]. The order is fixed by [forRun]: redaction outside retries, retries
/// outside journaling, and the timeout innermost
/// (docs/adr/0051-provider-decorator-chain.md). It is the intended production
/// path; constructing [AgentDeps] directly or resolving [LlmPort] from the
/// container still bypasses the decorators, and enforcing that is deferred.
///
/// The journal is shared, not copied: the decorator and the tool path use the
/// same instance, so both share one `seq` counter.
final class AgentDepsFactory {
  /// Creates the factory from the collaborators of [AgentDeps], in the same
  /// order.
  new(
    this._llm,
    this._registry,
    this._journal,
    this._policy,
    this._approvals,
    this._config,
    this._context,
    this._transcript, {
    this.daily,
    this.contextWindowTokens,
    this.callTimeout,
    this.retryAttempts = 0,
    this.redactionSecrets = const <String>[],
  });

  /// The undecorated model provider.
  final LlmPort _llm;

  /// Source of the tool snapshot for each step.
  final ToolRegistry _registry;

  /// Journal written before every call.
  final JournalPort _journal;

  /// The only component that decides whether a tool runs.
  final PolicyGate _policy;

  /// Owner decisions for [Decision.ask].
  final ApprovalService _approvals;

  /// Per-profile risk overrides.
  final AgentConfig _config;

  /// Starting conversation.
  final ContextBuilder _context;

  /// The transcript store, or `null` when the run has no transcript
  /// (ADR-0029).
  final TranscriptPort? _transcript;

  /// The daemon-wide daily spending ledger every run charges, or `null` when
  /// the daemon configured no daily limit.
  final DailySpendLedger? daily;

  /// The provider's reported context window in tokens, or `null` when the
  /// provider reported none (ADR-0031).
  ///
  /// A null window means every run compacts nothing: the loop makes no summary
  /// call and writes no compaction record.
  final int? contextWindowTokens;

  /// The configured per-call timeout, or `null` when no [TimedLlm] is applied.
  ///
  /// `null` is the no-`models`-block default: the provider's own transport
  /// timeout stays the only guard.
  final Duration? callTimeout;

  /// The extra calls [RetryingLlm] may make after the first; `0` makes exactly
  /// one call.
  final int retryAttempts;

  /// The secrets [RedactingLlm] removes from thrown error messages.
  ///
  /// Empty when no `models` entry supplied an API key.
  final Iterable<String> redactionSecrets;

  /// The journal every per-run decorator and the tool path write to.
  ///
  /// The same instance across runs, so the `seq` counter is shared.
  JournalPort get journal => _journal;

  /// The base tool registry the factory hands to a run that gets no override.
  ///
  /// The run service composes the per-run `task__spawn` slice on top of this
  /// for a `task` run (docs/spec/task-mode.md, section 29.4).
  ToolRegistry get registry => _registry;

  /// The default owner approval service of a run that gets none.
  ///
  /// The application service passes a per-run bridge to [forRun]; the bridge
  /// delegates here, so this stays the only component that talks to the owner.
  ApprovalService get approvals => _approvals;

  /// The collaborators of one run, with the model provider decorated by
  /// [JournalingLlm] for [runId].
  ///
  /// [approvals] replaces the factory's default approval service for this run
  /// only; when it is `null` the default is used. The application service
  /// passes a bridge that mirrors every ask into the run's bloc and the state
  /// publisher (docs/spec/domain.md, section 8.11), so the loop keeps calling
  /// one [ApprovalService] and nothing else changes.
  ///
  /// [boundary] replaces the boundary of this run: a fresh run leaves it
  /// `null` and one secure boundary is generated (ADR-0017), while a resume
  /// passes the boundary it rebuilt its base context with so the seeded
  /// untrusted blocks and the tool output share one nonce. It is also a test
  /// seam.
  ///
  /// [registry] replaces the base tool registry for this run only; the run
  /// service passes a composite that adds the `task__spawn` slice for a `task`
  /// run (docs/spec/task-mode.md, section 29.4). When it is `null` the base
  /// registry is used.
  ///
  /// [budget] is the run's mutable budget pool; the run service passes the same
  /// ledger it gave the `task__spawn` slice, so a subtask reservation lowers
  /// what the loop may still spend (section 29.4). When it is `null` the loop
  /// uses the immutable `run.budget`.
  ///
  /// [pause] is the owner's pause signal for this run; the run service passes
  /// the registry's signal for a pausable run, so `pauseRun` can stop the loop
  /// at the next step boundary (section 29.3). A subtask is given its parent's
  /// signal for the same reason. When it is `null` the run cannot be paused.
  AgentDeps forRun(
    RunId runId, {
    ApprovalService? approvals,
    UntrustedBoundary? boundary,
    ToolRegistry? registry,
    BudgetLedger? budget,
    PauseSignal? pause,
  }) {
    final transcript = _transcript;
    final window = contextWindowTokens;
    // Fixed order: Redacting outside Retrying, which is outside Journaling,
    // which is outside Timed. A timed-out attempt is therefore recorded as a
    // failed model call before the retry makes the next one, and only the
    // final error leaves the chain, already redacted (ADR-0051).
    final timed = callTimeout == null ? _llm : TimedLlm(_llm, callTimeout!);
    final llm = RedactingLlm(
      RetryingLlm(
        JournalingLlm(
          timed,
          _journal,
          runId,
          redactionSecrets: redactionSecrets,
        ),
        attempts: retryAttempts,
      ),
      secrets: redactionSecrets,
    );
    return AgentDeps(
      llm,
      registry ?? _registry,
      _journal,
      _policy,
      approvals ?? _approvals,
      _config,
      _context,
      boundary ?? UntrustedBoundary.generate(),
      transcript == null ? null : TranscriptRecorder(transcript, runId),
      budget: budget,
      daily: daily,
      pause: pause,
      compaction: window == null
          ? null
          : CompactionPolicy(window, compactionFraction, compactionKeepRecent),
    );
  }

  /// Rebuilds the opening messages of [run] for a resume
  /// (docs/spec/task-mode.md, section 29.3).
  ///
  /// The base context (system instructions, prompt, and context fragments) is
  /// followed by every message the transcript recorded, in `seq` order, so the
  /// resumed loop continues from the last completed step without relying on the
  /// memory of the process that paused. When the run has no transcript store
  /// the base context is returned unchanged.
  ///
  /// When the run has a compaction record, the record's summary replaces the
  /// transcript range it covers: the result is the base, the summary entry, and
  /// the entries outside `fromSeq`..`toSeq` (ADR-0031). Entries before
  /// `fromSeq` are not covered by the summary and are preserved. A record
  /// whose `fromSeq` is below 1, whose `fromSeq` is greater than its `toSeq`,
  /// or whose `toSeq` is greater than the transcript's last `seq` is corrupt
  /// and is ignored, so the full transcript is used instead. Replaying the same
  /// transcript twice yields the same list when no prompt file is rendered. A
  /// rendered prompt carries a fresh boundary nonce per call (ADR-0017), which
  /// changes the wrapper text but not its meaning; a test compares two calls
  /// without a prompt file to prove the determinism section 29.3 requires.
  Future<List<Message>> resumedContext(
    Run run, {
    UntrustedBoundary? boundary,
  }) async {
    final state = await resumedState(run, boundary: boundary);
    return [...state.base, for (final entry in state.recorded) entry.message];
  }

  /// The pieces of a resumed run's context: the fixed [ResumedState.base] and
  /// the compactable [ResumedState.recorded] items.
  ///
  /// [RunService.resume] hands the recorded items to the loop so a later
  /// compaction extends the previous summary's range instead of starting a new
  /// one (ADR-0031).
  Future<ResumedState> resumedState(
    Run run, {
    UntrustedBoundary? boundary,
  }) async {
    final base = await _context.build(
      run,
      boundary: boundary ?? UntrustedBoundary.generate(),
    );
    final port = _transcript;
    if (port == null) return ResumedState(base, const []);
    final entries = await port.transcriptForRun(run.id);
    final records = await _journal.compactionsForRun(run.id);
    if (records.isEmpty) {
      return ResumedState(base, [
        for (final entry in entries) CompactionEntry.recorded(entry),
      ]);
    }
    final last = records.last;
    final maxSeq = entries.isEmpty ? 0 : entries.last.seq;
    // A record whose fromSeq is not a real transcript position, whose range is
    // inverted, or whose toSeq is past the stored transcript is corrupt: the
    // full transcript is the only safe rebuild.
    if (last.fromSeq < 1 || last.fromSeq > last.toSeq || last.toSeq > maxSeq) {
      return ResumedState(base, [
        for (final entry in entries) CompactionEntry.recorded(entry),
      ]);
    }
    return ResumedState(base, [
      for (final entry in entries)
        if (entry.seq < last.fromSeq) CompactionEntry.recorded(entry),
      CompactionEntry.summary(
        message: Message.assistant(last.summary),
        taints: last.taints,
        coveredFrom: last.fromSeq,
        coveredTo: last.toSeq,
      ),
      for (final entry in entries)
        if (entry.seq > last.toSeq) CompactionEntry.recorded(entry),
    ]);
  }
}

/// The rebuilt pieces of a resumed run's context (ADR-0031).
final class ResumedState(
  /// The base context the loop treats as fixed: system instructions, prompt,
  /// and context fragments.
  final List<Message> base,

  /// The compactable transcript entries plus, when present, the previous
  /// compaction summary with the range it covers.
  final List<CompactionEntry> recorded,
);

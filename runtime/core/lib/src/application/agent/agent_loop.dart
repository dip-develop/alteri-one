// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../../domain/budget.dart';
import '../../domain/invocation.dart';
import '../../domain/messages.dart';
import '../../domain/policy.dart';
import '../../domain/run.dart';
import '../../domain/transcript.dart';
import 'agent_deps.dart';
import 'context_compaction.dart';
import 'run_result.dart';
import 'tool_output.dart';
import 'tool_set.dart';
import 'untrusted_wrap.dart';

/// Runs the agent loop of one run (docs/spec/domain.md, section 9).
///
/// The loop works only through the collaborators of [AgentDeps]:
/// [AgentDeps.llm] produces turns, [AgentDeps.registry] supplies the tool
/// snapshot of each step, [AgentDeps.policy] decides every call,
/// [AgentDeps.approvals] asks the owner when policy says so,
/// [AgentDeps.config] may raise a declared risk, [AgentDeps.context] builds the
/// opening messages, and [AgentDeps.journal] records policy denials and call
/// outcomes. The model's tool requests are intercepted and never executed by
/// the provider.
///
/// A policy denial and a call that reaches execution are journalled. Calls
/// refused before they start (`malformed`, `tool_unavailable`, `not_approved`)
/// are deliberately not journalled.
///
/// A step takes a fresh tool snapshot, asks the model for one turn, appends the
/// assistant message, and runs the requested tools concurrently. When the model
/// requests no tools the run is [RunCompleted]; when the step or wall-clock
/// budget is used up without such a reply it is [RunBudgetExceeded]
/// (section 8.3); when the owner has paused the run it is [RunPaused]
/// (docs/spec/task-mode.md, section 29.3).
///
/// [initialMessages] replaces the base context the loop would build from
/// [run]. A resume passes the base context, and [initialRecorded] carries the
/// transcript entries and the previous compaction summary so a later
/// compaction extends that summary's range instead of starting a new one
/// (section 29.3; ADR-0031). A fresh run leaves both `null`.
///
/// Cancellation, model failures, context failures, and registry failures
/// propagate to the caller; they are not loop outcomes.
Future<RunResult> runAgent(
  Run run,
  AgentDeps d, {
  List<Message>? initialMessages,
  List<CompactionEntry>? initialRecorded,
}) async {
  // Copy: the loop appends turns and results, and the builder may return a
  // shared or constant list.
  final List<Message> seed =
      initialMessages ?? await d.context.build(run, boundary: d.boundary);
  // Entries compaction may summarize: one per recorded message, carrying the
  // `seq` the store assigned and the taints active when it was appended. A
  // resumed run seeds them with the rebuilt transcript and the previous
  // summary. The seed is fixed context and is never summarized. The two lists
  // stay in lockstep; a failed transcript write breaks that and disables
  // compaction for the rest of the run rather than dropping a live message.
  final recorded = <CompactionEntry>[...?initialRecorded];
  final messages = [...seed, for (final entry in recorded) entry.message];

  // The wall clock starts before the first step; the loop checks it before each
  // step so a run that overruns `maxDuration` stops at `budgetExceeded`
  // (docs/spec/domain.md, section 8.3; docs/spec/task-mode.md, section 29.5).
  final startedAt = Stopwatch()..start();

  // Tokens consumed by this run's own model turns. The per-run `maxTokens`
  // check at the top of each step compares against this, and the daemon-wide
  // daily ledger is charged the same amount (section 29.5).
  var tokensUsed = 0;

  // The estimate at the last applied compaction. Hysteresis: the next one runs
  // only after the estimate has grown by a fraction of the window since then
  // (docs/spec/storage.md, section 15.7).
  var tokensAtLastCompaction = 0;

  // The effective budget is read fresh every step: a `task__spawn` reserves its
  // share from the ledger mid-loop, so the parent's remaining steps and output
  // tokens drop and it stops at `budgetExceeded` sooner (section 29.4). A run
  // without a ledger keeps the immutable `run.budget`.
  for (var step = 0; ; step++) {
    run.cancel.throwIfCancelled();
    // The owner's pause is checked at the same point as cancellation: the
    // previous step's call has finished, and no new call starts while the
    // signal is set (docs/spec/task-mode.md, sections 29.3 and 29.5).
    if (d.pause?.isPaused ?? false) {
      return RunResult.paused();
    }

    final Budget budget = _effectiveBudget(run, d);

    // The step, wall-clock, token, and daily-spending caps are checked before
    // each step; exhausting any moves the run to `budgetExceeded`
    // (section 8.3). The per-reply `maxOutputTokens` cap is passed to the model
    // below. The token check uses the effective (ledger-adjusted) `maxTokens`,
    // so a subtask reservation lowers what the parent may still spend; the
    // daily check is global across every run of the daemon.
    if (step >= budget.maxSteps ||
        startedAt.elapsed >= budget.maxDuration ||
        tokensUsed >= budget.maxTokens ||
        (d.daily?.exceeded ?? false)) {
      return RunResult.budgetExceeded();
    }

    // Compaction runs before the model call, so the summary replaces the older
    // turns in the context this step sends (docs/spec/storage.md, section
    // 15.7). It is a task-mode feature and a no-op without a reported context
    // window.
    final compaction = run.mode == RunMode.task ? d.compaction : null;
    if (compaction != null) {
      final outcome = await _compactIfNeeded(
        run,
        d,
        compaction,
        messages,
        recorded,
        seed.length,
        tokensAtLastCompaction,
      );
      tokensAtLastCompaction = outcome.tokensAtLastCompaction;
      final summaryUsage = outcome.usage;
      if (summaryUsage != null) {
        // The summary call spends tokens like a main turn; charge it to the
        // same per-run and daily limits (section 29.5).
        tokensUsed += summaryUsage.totalTokens;
        d.daily?.charge(summaryUsage.totalTokens);
      }
    }

    // A fresh snapshot on every step: a tool unloaded mid-run disappears from
    // the next step and its later calls become `tool_unavailable`.
    final tools = d.registry.snapshot(run.profile);

    final turn = await d.llm.complete(
      messages: messages,
      tools: tools.specs,
      maxOutputTokens: budget.maxOutputTokens,
    );
    messages.add(turn.assistant);
    // The transcript is a projection: it is written after the message is
    // appended and its failure never changes the run (ADR-0029). The taint
    // labels are copied by the recorder, so a later change does not mutate the
    // entry. The summary is never written here: compaction only rewrites the
    // context, never the stored transcript.
    final assistantSeq = await d.transcript?.record(
      turn.assistant,
      taints: run.taints,
    );
    if (assistantSeq != null) {
      recorded.add(
        CompactionEntry.recorded(
          TranscriptEntry(
            run.id,
            assistantSeq,
            turn.assistant,
            Set.of(run.taints),
            DateTime.now().toUtc(),
          ),
        ),
      );
    }
    // Charge the tokens this turn consumed: the per-run `maxTokens` budget is
    // enforced at the top of the next step, and the daemon-wide daily limit is
    // charged here so a later run sees the spend (section 29.5). A provider
    // that reports no usage leaves both untouched.
    final TokenUsage? usage = turn.usage;
    if (usage != null) {
      tokensUsed += usage.totalTokens;
      d.daily?.charge(usage.totalTokens);
    }
    // Checked before branching: a cancel requested during the model call must
    // propagate rather than look like a completed run, and must arrive before
    // any tool of the turn runs (see the class documentation).
    run.cancel.throwIfCancelled();

    if (!turn.hasToolCalls) {
      return RunResult.completed(turn.text);
    }

    final results = await Future.wait(
      turn.toolCalls.map((call) => _invoke(run, tools, call, d)),
    );
    // Likewise for a cancel requested while the tools ran. On the
    // `maxSteps`-exhausted path, leaving the loop silently would report the
    // budget outcome instead of the cancellation.
    run.cancel.throwIfCancelled();
    final toolResults = Message.toolResults(results);
    messages.add(toolResults);
    final resultsSeq = await d.transcript?.record(
      toolResults,
      taints: run.taints,
    );
    if (resultsSeq != null) {
      recorded.add(
        CompactionEntry.recorded(
          TranscriptEntry(
            run.id,
            resultsSeq,
            toolResults,
            Set.of(run.taints),
            DateTime.now().toUtc(),
          ),
        ),
      );
    }
  }
}

/// Compacts [messages] in place when the run approaches its context window
/// (docs/spec/storage.md, section 15.7; ADR-0031).
///
/// The trigger reads the in-memory [messages] (the seed plus the recorded
/// tail). The summary replaces the recorded tail only; the seed (system
/// instructions and context) is kept, and the summary entry is prepended to the
/// recent entries. The summary entry carries the range it covers, so a later
/// compaction extends that range instead of starting a new one. The compaction
/// record is journaled before the loop's next model call, so a resume rebuilds
/// the same context; the transcript itself is never rewritten (ADR-0029).
///
/// Returns the summary call's usage for the loop to charge and the estimate at
/// the applied compaction (or [tokensAtLastCompaction] when none ran). Every
/// failure path leaves [messages] unchanged: no transcript recorder, a tail
/// that does not match the recorded entries, a summary that produced no event,
/// or a journal write that threw. All of them are safe because the full
/// transcript remains the source of truth for a resume.
Future<({TokenUsage? usage, int tokensAtLastCompaction})> _compactIfNeeded(
  Run run,
  AgentDeps d,
  CompactionPolicy policy,
  List<Message> messages,
  List<CompactionEntry> recorded,
  int seedLength,
  int tokensAtLastCompaction,
) async {
  ({TokenUsage? usage, int tokensAtLastCompaction}) unchanged(
    TokenUsage? usage,
  ) => (usage: usage, tokensAtLastCompaction: tokensAtLastCompaction);

  if (d.transcript == null) return unchanged(null);
  // Compaction only rewrites a tail that the transcript also holds, so the
  // event's seq range and the kept messages agree.
  if (recorded.length != messages.length - seedLength) return unchanged(null);
  if (!compactionTriggered(
    messages,
    policy.windowTokens,
    policy.triggerFraction,
  )) {
    return unchanged(null);
  }
  // Hysteresis: new material must be worth a summary. The estimate has to have
  // grown by a fraction of the window since the last compaction, and the
  // eligible range itself must be at least that large so it removes enough.
  final hysteresis = (policy.windowTokens * compactionHysteresisFraction)
      .ceil();
  if (estimatedTokens(messages) - tokensAtLastCompaction < hysteresis) {
    return unchanged(null);
  }
  final split = recorded.length - policy.keepRecent;
  if (split <= 1) return unchanged(null);
  final rangeEstimate = estimatedTokens([
    for (final entry in recorded.take(split)) entry.message,
  ]);
  if (rangeEstimate < hysteresis) return unchanged(null);

  final compacted = await compact(
    messages: recorded,
    llm: d.llm,
    windowTokens: policy.windowTokens,
    keepRecent: policy.keepRecent,
    triggerFraction: policy.triggerFraction,
    triggerMessages: messages,
  );
  final event = compacted.event;
  final usage = compacted.usage;
  if (event == null) return unchanged(usage);

  try {
    await d.journal.appendCompaction(
      runId: run.id,
      fromSeq: event.fromSeq,
      toSeq: event.toSeq,
      summary: event.summary,
      taints: event.taints,
    );
  } catch (_) {
    // Invariant 5: an unrecorded compaction is not used, so a resume rebuilds
    // the complete transcript instead of a summary no record refers to.
    return unchanged(usage);
  }

  recorded
    ..clear()
    ..addAll(compacted.entries);
  final rebuilt = [...messages.take(seedLength), ...compacted.messages];
  messages
    ..clear()
    ..addAll(rebuilt);
  return (usage: usage, tokensAtLastCompaction: estimatedTokens(messages));
}

/// The budget the loop must honor for [run]: the ledger's remaining budget when
/// the run has one, otherwise the immutable `run.budget` (section 29.4).
Budget _effectiveBudget(Run run, AgentDeps d) =>
    d.budget?.remaining ?? run.budget;

/// Handles one tool call: policy, approval, journal, and execution.
///
/// The order is fixed (docs/spec/domain.md, section 9). Refusals before a call
/// starts (`malformed`, `tool_unavailable`, `not_approved`) are not journalled;
/// a policy denial is.
///
/// The taint is added after the successful journal write and before the result
/// is returned, and the tool output is truncated and then wrapped in the run's
/// boundary when the tool declares `untrustedOutput` (ADR-0017). Taint order is
/// unchanged, which has one consequence: the tool calls of one turn run through
/// `Future.wait`, so a taint added by one sibling may not be visible to its
/// siblings until the next step. The documented behaviour is a limitation, not
/// a fix; serializing a turn's calls is a separate decision.
Future<ToolResultBlock> _invoke(
  Run run,
  ToolSet tools,
  ToolCall call,
  AgentDeps d,
) async {
  if (call.isMalformed) {
    return ToolResultBlock.error(
      call.id,
      'malformed_arguments: ${call.reason}',
    );
  }

  final tool = tools.byLlmName(call.name);
  if (tool == null) {
    return ToolResultBlock.error(call.id, 'tool_unavailable');
  }

  final spec = tool.spec;
  // Configuration may raise the declared risk, never lower it. The override is
  // looked up by the canonical name; policy and journal use the LLM name.
  final risk = effectiveRisk(spec.risk, d.config.riskFor(spec.name));

  switch (d.policy.decide(
    tool: call.name,
    risk: risk,
    taints: run.taints,
    caps: run.capabilities,
  )) {
    case Decision.deny:
      await d.journal.denied(run.id, call.name, risk, 'policy');
      return ToolResultBlock.error(call.id, 'denied');
    case Decision.ask:
      if (!await d.approvals.ask(run, spec, call.input)) {
        return ToolResultBlock.error(call.id, 'not_approved');
      }
      break;
    case Decision.allow:
      break;
  }

  // Written (and flushed) before the side effect; if this throws, the tool
  // must not run, so the error propagates.
  final seq = await d.journal.started(run.id, call.name, risk);

  // Each invocation gets its own token, so a timeout can abandon this call
  // without cancelling the run. The tool receives that token, not `run.cancel`.
  final token = run.cancel.child();
  final Object? out;
  try {
    out = await tool
        .call(call.input, token)
        .timeout(Duration(milliseconds: spec.timeoutMs));
  } catch (e) {
    // `Future.timeout` does not cancel the tool, so request cancellation
    // explicitly. The status stays `failed`: `unknownOutcome` would be a spec
    // decision (docs/spec/open-questions.md, Q14).
    token.cancel();
    // The full error text stays in the journal so internal details do not
    // leak into the model context.
    await d.journal.finished(run.id, seq, InvocationStatus.failed, '$e');
    return ToolResultBlock.error(call.id, 'failed');
  }

  // Journal, taint, and truncation happen outside the try: a failure in any
  // of them must not overwrite the record of a successful call.
  await d.journal.finished(run.id, seq, InvocationStatus.succeeded, null);
  if (spec.untrustedOutput) {
    run.addTaint(UntrustedSource(call.name));
  }
  final Object? truncated = truncateToolOutput(out, spec.maxOutputBytes);
  if (!spec.untrustedOutput || truncated == null) {
    return ToolResultBlock.ok(call.id, truncated);
  }
  return ToolResultBlock.ok(
    call.id,
    wrapUntrusted(d.boundary, toolOutputText(truncated)),
  );
}

# 8–9. Domain, states, agent loop

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 8. Domain

The domain is pure Dart in `alteri_one_core/lib/src/domain/`. It does not import genkit, shelf, hive, injectable, flutter, or `dart:io`.

### 8.1 Run states

Transitions are a pure function. An invalid transition throws an exception; it is never ignored.

```dart
enum RunState {
  queued,
  running,
  waitingApproval,
  completed,
  failed,
  cancelled,
  budgetExceeded,
  interrupted,
  paused,
}

enum RunEvent {
  start,
  requestApproval,
  approvalGranted,
  approvalDenied,
  complete,
  fail,
  cancel,
  exceedBudget,
  crash,
  recover,
  pause,
  resume,
}

final class InvalidTransition implements Exception {
  const InvalidTransition(this.from, this.event);
  final RunState from;
  final RunEvent event;
}

RunState transition(RunState from, RunEvent event) => switch ((from, event)) {
      (RunState.queued, RunEvent.start) => RunState.running,
      (RunState.running, RunEvent.requestApproval) => RunState.waitingApproval,
      (RunState.waitingApproval, RunEvent.approvalGranted) => RunState.running,
      (RunState.waitingApproval, RunEvent.approvalDenied) => RunState.running,
      (RunState.running, RunEvent.complete) => RunState.completed,
      (RunState.running, RunEvent.fail) => RunState.failed,
      (RunState.running || RunState.waitingApproval, RunEvent.cancel) => RunState.cancelled,
      (RunState.running, RunEvent.exceedBudget) => RunState.budgetExceeded,
      (RunState.running || RunState.waitingApproval, RunEvent.crash) => RunState.interrupted,
      (RunState.interrupted, RunEvent.recover) => RunState.queued,
      (RunState.running, RunEvent.pause) => RunState.paused,
      (RunState.paused, RunEvent.resume) => RunState.running,
      (RunState.paused, RunEvent.cancel) => RunState.cancelled,
      (RunState.paused, RunEvent.crash) => RunState.interrupted,
      _ => throw InvalidTransition(from, event),
    };
```

Terminal states (`completed`, `failed`, `cancelled`, `budgetExceeded`) have no outgoing transitions. `approvalDenied` returns an error to the model, and the run continues.

### 8.2 Risk, taint labels, capabilities, and the decision

```dart
import 'dart:math' show min;

enum Risk { read, write, external, destructive }
enum Decision { allow, ask, deny }
enum MemoryRights { none, read, propose, auto }

/// Configuration may raise a tool's risk but never lower its declared risk.
Risk effectiveRisk(Risk declared, Risk? configured) =>
    configured != null && configured.index > declared.index ? configured : declared;

/// Taint label: an untrusted data source. An empty set means the run is clean.
extension type UntrustedSource(String value) {}

/// Run capabilities. A subtask receives the intersection of its requested
/// capabilities with its parent's capabilities.
final class RunCapabilities(
  final Set<String> tools,            // LLM names, for example weather__forecast
  final Set<String> netHosts,
  final List<String> fsRoots,
  final MemoryRights memory,
) {
  RunCapabilities narrow(RunCapabilities requested) => RunCapabilities(
        requested.tools.intersection(tools),
        requested.netHosts.intersection(netHosts),
        [for (final r in requested.fsRoots) if (fsRoots.any((p) => r.startsWith(p))) r],
        MemoryRights.values[min(memory.index, requested.memory.index)],
      );
}

final class PolicyGate(final Map<Risk, Decision> profileRules, final bool hasInteractiveChannel) {
  /// The order of checks is fixed. The model does not take part in the decision.
  Decision decide({
    required String tool,
    required Risk risk,
    required Set<UntrustedSource> taints,
    required RunCapabilities caps,
  }) {
    // 1. Capability: a tool missing from the run's capabilities is denied without asking.
    if (!caps.tools.contains(tool)) return Decision.deny;

    // 2. Taint: a tainted run cannot perform external or destructive actions without a human.
    if (taints.isNotEmpty && risk.index >= Risk.external.index) {
      if (risk == Risk.destructive) return Decision.deny;
      return hasInteractiveChannel ? Decision.ask : Decision.deny;
    }

    // 3. Profile rules.
    final rule = profileRules[risk] ?? Decision.deny;
    if (rule == Decision.ask && !hasInteractiveChannel) return Decision.deny;
    return rule;
  }
}
```

A tool declares `untrustedOutput` (default `true`). Its output adds a taint label to the run. An extension that returns only its own computations without external data sets `false`. The field is part of `ToolSpec` (section 10).

Taint labels are never cleared by the run itself. Only the owner can clear a label, through confirmation or an explicit reset in configuration. A label applies to the whole run, not to individual values.

### 8.3 Budget

```dart
final class Budget(
  final int maxSteps,
  final int maxTokens,
  final Duration maxDuration,
  final int maxOutputTokens,
) {
  factory Budget.standard() => Budget(12, 60_000, const Duration(seconds: 180), 2_048);
  factory Budget.task() => Budget(200, 60_000, const Duration(hours: 8), 2_048);
}
```

The effective budget of a run is the profile's `budget`. A `task` run whose profile has no explicit `budget` block uses `Budget.task()`; an explicit block wins. `chat` and `resident` runs keep the profile budget, defaulting to `Budget.standard()`, and `max_tokens` still comes from the profile ([ADR-0049](../adr/0049-task-mode-default-budget.md)). In the YAML the wall clock is `max_seconds`; it maps to `Budget.maxDuration`.

All four limits are enforced by the loop ([ADR-0032](../adr/0032-token-usage-budget.md)); `max_tokens` and the global daily limit are enforced once the provider reports `Turn.usage`. Budgets are set per run. A global daily spending limit is configured as well (section 14.3). Exceeding a budget moves the run to `budgetExceeded`.

### 8.4 Journal step

```dart
enum InvocationStatus { started, succeeded, failed, denied, unknownOutcome }

final class Invocation(
  final int seq,
  final RunId runId,
  final String tool,
  final Risk risk,
  final InvocationStatus status,
  final DateTime at,
  final String? error,
);
```

Tool input and output are not stored in `Invocation`. They are exposed through a separate resource with its own scope (section 16) because they may contain personal data.

### 8.5 Domain ports

Ports are `abstract interface class`. Implementations live in `infrastructure/`.

```dart
abstract interface class LlmPort {
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  });
}

abstract interface class JournalPort {
  /// Returns the seq. The record is flushed to disk before this returns.
  Future<int> started(RunId runId, String tool, Risk risk);
  Future<void> denied(RunId runId, String tool, Risk risk, String reason);
  Future<void> finished(RunId runId, int seq, InvocationStatus status, String? error);
  Future<List<Invocation>> forRun(RunId runId);
}

abstract interface class MemoryPort {
  Future<MemoryId> store(MemoryDraft draft, {required RunId? runId, required bool untrusted});
  Future<List<MemoryEntry>> recall(MemoryQuery query);
  Future<void> forget(MemoryId id);
}

abstract interface class ToolPort {
  ToolSpec get spec;
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel);
}
```

`Message`, `MessageRole`, `ToolCall`, `ToolResultBlock`, `Turn`, and `LlmPort` are declared in `alteri_one_provider_api` and re-exported by the core (ADR-0018). `RunId`, `MemoryId`, `CancelToken`, and `Budget` remain core domain types. `ToolSpec` and `Risk` are shared with the contracts. `outputSchema` is an optional JSON Schema on `complete` (ADR-0060); a provider that cannot constrain output ignores it.

This sketch lists the ports and their central methods, not every method of each port. In particular, model calls use a start method plus the existing `seq`-addressed `finished(...)`: the application-layer `JournalingLlm` decorator wraps `LlmPort`, holds the `RunId`, calls `JournalPort.modelStarted` before the call, closes that record through `finished`, and reads the records back with `JournalPort.modelCallsForRun`. The section 9 loop does not journal model calls itself ([ADR-0012](../adr/0012-model-call-journaling.md)).

### 8.6 Memory

- `MemoryEntry` is a short fact, not a transcript. Fields: `id`, `text`, `source` (`user` or `agent`), `createdAt`, `runId`, `tags`, `untrusted`.
- The agent works with memory according to its `MemoryRights`: `read`, `propose`, or `auto`. The default is `propose`: the agent proposes an entry and the owner confirms it through a channel or the CLI. `auto` is enabled explicitly in a profile and is never granted to extensions without the owner's permission.
- If a run read untrusted content, its memory writes are marked `untrusted: true`. When recalled, such entries enter the context as untrusted fragments.
- Memory CLI and HTTP routes are post-MVP; the MVP backend is used by the run loop.
- Search in the MVP matches tokens and ranks results. Vector search comes after the MVP, through the `/v1/embeddings` endpoint of the local server, if it supports it.
- Encryption at rest applies to memory only (section 15.4). The `memory_hive` backend refuses to open without a configured key.
- Retention is explicit deletion. Importance and a TTL based on it are post-MVP/not implemented: the 90-day TTL for low-importance entries and the no-TTL rule for owner-confirmed entries are not wired (owner decision, [ADR-0006](../adr/0006-owner-decisions-part2.md)).

### 8.7 Triggers and loops

- `TriggerEvent` carries `chainId` and `depth`. An event produced by a run receives `depth + 1` and the same `chainId`.
- The default depth limit is 3. Exceeding it rejects the event and records it in the durable rejection log.
- A rate limit is set per trigger with `max_per_hour`. A `null` value means unlimited; there is no default. An over-limit event is dropped and recorded in the same log.
- The time zone is the system time zone. Runs missed while the daemon was down produce a single run at startup. Webhooks verify an HMAC-SHA256 signature over the raw body.
- A run-produced event goes out at `depth + 1` with the same `chainId`; an event at or over the depth limit is rejected and its rejection is recorded in `TriggersState.rejections` and logged. The rejection is persisted in the `rejections` box through `TriggerRejectionStorePort` (newest 200 per trigger), and `useTriggers` seeds the in-memory log from it on startup, so a rejection survives a restart (section 15.1, [ADR-0047](../adr/0047-durable-trigger-rejection-records.md)). The configuration surface, persistence, missed-run collapse, and webhook HMAC are [ADR-0036](../adr/0036-trigger-configuration-persistence-webhook.md); the triggered-run mode is [ADR-0037](../adr/0037-triggered-run-creation-and-service-install.md).

### 8.8 Context and channels

- `ContextFragment(source, text, untrusted)`. Context providers return fragments before a run starts.
- The core wraps `untrusted` fragments in a block with a random boundary (section 13).
- A channel is two-way communication with a person: `inbound` starts a run, `send` delivers a reply, and `askApproval` waits for a decision. No answer before the per-mode approval timeout means refusal: 60 seconds for a chat or resident run, which continues after the refusal, and 24 hours for a task run, whose top-level run pauses (`task-mode.md`, section 29.3; [ADR-0038](../adr/0038-task-approval-timeout-and-pause.md)).
- The interactive half of an approval is a port, `ApprovalChannel`, with one method `askApproval(ApprovalPrompt)`; `ApprovalPrompt` carries the run, the LLM tool name, the input, and the deadline. The adapter that ships with the core, `StdinApprovalChannel`, renders the prompt on standard output and reads one line from standard input; its I/O is injectable. In the daemon the default channel is `ApiApprovalChannel`: it observes the run-scoped registrations of `ApprovalDecisionSink` and answers from `POST /v1/approvals/{id}`. An `ask` with no connected client waits the full per-mode window and then refuses; it is never denied just because no client is attached ([ADR-0045](../adr/0045-api-approval-transport.md)).
- `ChannelApprovalService` implements `ApprovalService` over an `ApprovalChannel` and is also a `ReasonedApprovalService`: its `decide` returns an `ApprovalOutcome` (`granted`, `refused`, `timeout`, `channelError`) and `ask` is the boolean view of it. It applies the timeout by racing the channel against the deadline: no answer is `timeout`, and a throw or a closed channel is `channelError`; both refuse the call and the audit record keeps the reason (section 15.1). The timeout is selected by run mode, and the approval record carries the same window. It decides nothing itself — `PolicyGate` remains the only decision point (section 8.2).
- MVP channels: CLI and Flutter. A messenger channel comes after the MVP.

### 8.9 Skills

- A skill is a markdown file `SKILL.md` with YAML frontmatter (`name`, `description`) and a body with instructions. The format is compatible with `genkit_middleware`; M5 ships a `SkillParser` port with a `genkit_middleware`-compatible parser (the dialect confirmed against `genkit_middleware` 1.0.3, T10), so no hard `genkit_middleware` dependency is pulled into the core.
- Only `name` and `description` of each skill enter the system prompt. The body is loaded by the `skill.load` tool.
- A skill is not executed, but it affects model behavior. Skills provided by extensions take effect only after the owner approves them in `extensions/*.yaml`; `skill.load` serves only an approved skill's body, and an unapproved skill is excluded from the prompt.

### 8.10 State: bloc

`bloc` 9.x (pure Dart) manages long-lived state components in the core. Logic stays in the pure domain functions (section 8.1).

| Component | Type | Transformer | State |
|---|---|---|---|
| `RunBloc` (one per run) | Bloc | `sequential` | current run state, step counters, pending approval |
| `ApprovalsBloc` | Bloc | `sequential` | pending approvals; the first decision wins |
| `ExtensionsBloc` | Bloc | `sequential` | registry: loaded, draining, crashed, stopped |
| `SchedulerBloc` | Bloc | `droppable` | schedule ticks: a tick is skipped while the previous one is still running |
| `TriggersCubit` | Cubit | — | enabled flags and the time of the last firing |
| `ChannelsCubit` | Cubit | — | channel status: connected or unavailable |

Rules:
1. Blocs contain no policy, no access decisions, and no domain computation. A handler calls a pure function, performs an effect through a port, and adds the next event.
2. Effects (model call, tool call, channel send) are performed in the handler, not in `emit`. Every effect is written to the journal before it runs (section 15.2).
3. `Bloc.observer` is configured once in the composition root. It writes logs, metrics, and diagnostic data. It is **not** the journal: the application service writes the journal explicitly, before the effect.
4. Transformers: `sequential()` by default. `droppable()` for ticks and periodic work. `restartable()` only where the latest result matters. `concurrent()` is not used in the core without a justification.
5. State tests use `bloc_test` ^10 against bloc 9.2 (T14, [`open-questions.md`](open-questions.md)).
6. `flutter_bloc` is forbidden in the core. Clients use it separately.
7. `bloc_signals` is not used.
8. `RunService` drives `ApprovalsBloc`: it adds an `ApprovalRequestedEvent` before it asks the channel and an `ApprovalDecidedEvent` after, and it writes the request to the journal before the prompt and the decision, with its reason, after the answer (section 15.2). The bloc is a projection, not the source of truth; the `approvals` box is.
9. Approvals of one run are serialized through a per-run `SerialQueue`: a turn's tool calls run with `Future.wait`, so two `ask` calls can overlap, and the second request is journalled, published, and asked only after the first one is resolved (`open-questions.md`). `RunBloc` therefore never holds two pending approvals.

`SchedulerBloc` (`droppable`) evaluates due cron/interval triggers on a tick, starts a run through `TriggerRunStarterPort`, and skips a tick while the previous one is still running. `TriggersCubit` holds the enabled flags, the last-firing time, and the rejection list, and enforces the depth limit and `max_per_hour`. Both are driven by the daemon over `TriggerStorePort`; `TriggersCubit` also persists and restores its rejection list through `TriggerRejectionStorePort` (section 15.1, [ADR-0047](../adr/0047-durable-trigger-rejection-records.md)), and neither holds policy or `dart:io` ([ADR-0036](../adr/0036-trigger-configuration-persistence-webhook.md), [ADR-0037](../adr/0037-triggered-run-creation-and-service-install.md)).

### 8.11 State observation by extensions

An extension can subscribe to state. Examples: a notification when a run fails, a dashboard of pending approvals, an audit of denied calls, pausing triggers when a budget is exhausted.

Mechanics:
1. Bloc state changes become serializable `AgentEvent` values in one place, the `StatePublisher` of the application layer. Extensions receive the same events that clients receive over SSE. There is no separate channel for extensions.
2. Observation topics: `runs`, `approvals`, `extensions`, `triggers`, `channels`, and `memory.meta` (entry metadata only, no text). An extension lists its topics in the manifest (`observes:`), and the owner grants them in `extensions/*.yaml`.
3. On subscription, the extension receives a snapshot of the topic, then the events.
4. Each subscriber has a bounded queue. For `runs.progress`, events are coalesced and only the latest value is kept. For `approvals.*` and `runs.finished`, delivery is guaranteed: if the queue overflows, the subscriber is disconnected with the code `resync_required` and must request a new snapshot. M5 makes the bound a per-topic capacity map (`StatePublisher.withLimits`, T15): the chosen defaults are `runs` 256, `approvals` 128, `extensions` 64, `triggers` 64, `channels` 32, `memory.meta` 64, verified by deterministic per-topic overflow tests.
5. Extensions do not receive bloc objects, do not call `add()`, and do not change state directly. They act only through tools, triggers, channels, and the host API. Every state transition therefore follows one path and appears in the journal.
6. Built-in extensions use the same path, with no special cases.
7. Feedback through observation (an observer starts a run that changes state) is bounded by the loop protection: `chainId` and `depth` (section 8.7).

On `hello`, for each `topic in manifest.observes ∩ owner-granted`, the host subscribes the extension to the `StatePublisher` (snapshot then live events as `AgentEvent` frames), applies pause/resume backpressure, and turns a `StatePublisherResyncRequired` into a `resync_required` frame that makes the extension re-subscribe. `memory.meta` is metadata only.

## 9. Agent loop

The loop lives in the application layer. It works only through `LlmPort`, `ToolPort`, and `PolicyGate`. Tool calls are intercepted before execution: genkit does not run tools by itself.

The loop does not journal the model call itself. `d.llm` arrives already wrapped in the application-layer `JournalingLlm` decorator, which writes the `modelStarted` record and flushes it before delegating to the provider, then records `succeeded` or `failed` after the call returns or throws, and rethrows the original error ([ADR-0012](../adr/0012-model-call-journaling.md)).

Before the model call of each step of a `task` run, the loop checks whether the estimated context has reached 75 % of the provider-reported context window. When it has, the eligible range holds at least two entries, the estimate has grown by at least 10 % of the window since the last compaction, and the range itself is at least 10 % of the window, the range is replaced by a summary produced through the same `LlmPort`, and a `compaction` record is journaled before the next `model` record ([ADR-0031](../adr/0031-context-compaction.md), section 15.7). The summary is in-memory only: the transcript stays complete. A run whose provider reports no window compacts nothing, and a `chat` or `resident` run does not compact at all.

```dart
Future<RunResult> run(Run run, AgentDeps d) async {
  final messages = await d.context.build(run);

  for (var step = 0; step < run.budget.maxSteps; step++) {
    run.cancel.throwIfCancelled();

    final tools = d.registry.snapshot(run.profile);     // snapshot taken on every step
    final turn = await d.llm.complete(
      messages: messages,
      tools: tools.specs,
      maxOutputTokens: run.budget.maxOutputTokens,
    );
    messages.add(turn.assistant);

    if (turn.toolCalls.isEmpty) return .completed(turn.text);

    final results = await Future.wait(
      turn.toolCalls.map((c) => _invoke(run, tools, c, d)),
    );
    messages.add(.toolResults(results));
  }
  return .budgetExceeded();
}

Future<ToolResultBlock> _invoke(Run run, ToolSet tools, ToolCall call, AgentDeps d) async {
  if (call.isMalformed) {
    return .error(call.id, 'malformed_arguments: ${call.reason}');
  }
  final tool = tools.byLlmName(call.name);
  if (tool == null) {
    return .error(call.id, 'tool_unavailable');         // unloaded between steps
  }

  final risk = effectiveRisk(tool.spec.risk, d.config.riskFor(tool.spec.name));
  switch (d.policy.decide(tool: call.name, risk: risk, taints: run.taints, caps: run.capabilities)) {
    case Decision.deny:
      await d.journal.denied(run.id, call.name, risk, 'policy');
      return .error(call.id, 'denied');
    case Decision.ask:
      if (!await d.approvals.ask(run, tool.spec, call.input)) {
        return .error(call.id, 'not_approved');
      }
    case Decision.allow:
      break;
  }

  final seq = await d.journal.started(run.id, call.name, risk);   // flushed to disk before the call
  try {
    final out = await tool.call(call.input, run.cancel)
        .timeout(Duration(milliseconds: tool.spec.timeoutMs));
    await d.journal.finished(run.id, seq, .succeeded, null);
    if (tool.spec.untrustedOutput) run.taints.add(UntrustedSource(call.name));
    return .ok(call.id, _truncateUntrusted(out, tool.spec.maxOutputBytes));
  } catch (e) {
    await d.journal.finished(run.id, seq, .failed, '$e');
    return .error(call.id, 'failed');   // details go to the journal, not to the model context
  }
}
```

Tool outputs are always untrusted and are truncated to `maxOutputBytes`. The full error text is not passed to the model context, so internal details do not leak.

The truncation of an untrusted output and the wrapping of it in the run's boundary are two separate pure functions (`truncateToolOutput` and `wrapUntrusted` in `runtime/core/lib/src/application/agent/`, [ADR-0017](../adr/0017-untrusted-boundary-wrapping.md)). The loop truncates first and wraps second, so the wrapper overhead is not counted against `maxOutputBytes`; it wraps only outputs whose tool declares `untrustedOutput`, and the taint order above is unchanged. The boundary is generated per run and lives on `AgentDeps`, never on `Run`; it is not journalled.

The following details of the pseudo-code above differ deliberately. `Run.addTaint` stands in for `run.taints.add`. Cancellation is re-checked after the model call and again after the tool batch, before a result is returned. Both versions truncate after the journal write; the difference is that taint application and truncation run outside the `try`, so neither can rewrite an already-written `succeeded` record. A timed-out call stays `failed`. See `open-questions.md`.

Generation: the HTTP-only adapter returns tool requests without executing them (the genkit `returnToolRequests` path of ADR-0018 was dropped, [ADR-0019](../adr/0019-llama-cpp-http-only-adapter.md)). The adapter in `alteri_one_provider_llama_cpp` converts the response into a `Turn`. A `ToolCall` with invalid arguments is marked `malformed` without failing the run.

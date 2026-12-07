# 15. Storage

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 15.1 Boxes

| Box | Type | Key | Value |
|---|---|---|---|
| `runs` | `Box<String>` | `run:{id}` | run JSON (post-MVP; runs are in memory today) |
| `steps` | `LazyBox<String>` | `{runId}:{seq:012}` | journal step JSON, append-only |
| `memory` | `LazyBox<String>` | `mem:{id}` | memory entry JSON |
| `approvals` | `Box<String>` | `appr:{id}` | approval request JSON |
| `triggers` | `Box<String>` | `trig:{id}` | trigger last-fire/next-fire JSON (`v`, `lastFired`, `nextFire`) |
| `rejections` | `Box<String>` | `rej:{triggerId}:{epochMicros}` | trigger rejection JSON (`v`, `triggerId`, `chainId`, `depth`, `reason`, `at`) |
| `meta` | `Box<String>` | `seq`, `schema` | counters and format version |

- The MVP implementation opens the `steps`, `meta`, `approvals`, `triggers`, and `rejections` boxes (and the `transcripts` and `checkpoints` boxes of section 15.6). It keeps runs in memory: there is no `runs` box and no startup reload of runs. The `memory` box belongs to the `memory_hive` backend.
- A normal `Box` keeps all values in memory. The journal and memory grow, so `steps` and `memory` are `LazyBox`es.
- Values are JSON strings, not type adapters. The format is controlled by the project. Each object carries a version field `v`.
- `steps` holds all journal record kinds: `tool` (tool invocation), `model` (model call), `lifecycle` (run lifecycle), `host_call` (denied extension host call, not run-scoped), `host_effect` (host effect written before it runs, invariant 5), and `compaction` (context-compaction summary, section 15.7). A `kind` field discriminates them; the format version `v` stays `1`. A record without `kind` predates the discriminator and is read as a tool invocation. All kinds share the same `seq` counter.
- A `lifecycle` record carries `runId`, `seq`, the `event` name (`runStarted`, `runFinished`, `approvalRequested`, or `approvalResolved`), `at`, and only the payload fields of that event: `profile`; `state` and `result`; `approvalId` and `tool`; `approvalId` and `granted` (section 10.4 of `contracts.md`, [ADR-0021](../adr/0021-run-lifecycle-journal-record.md)). `forRun` and `modelCallsForRun` filter by exact `kind`, so they skip these records.
- A `host_call` record carries `seq`, `extensionId`, `operation`, `permission`, and `at`; it is written when the host denies a call and is not run-scoped, so a run-scoped reader never sees it. A `host_effect` record carries `runId`, `seq`, `op`, `path`, `risk`, `beforeHash`, `afterHash`, and `at`; it is written and flushed before the effect runs (invariant 5).
- A `compaction` record carries `runId`, `seq`, `fromSeq`, `toSeq`, `summary`, `taints`, and `at`; `fromSeq`/`toSeq` are the first and last transcript `seq` the summary replaces, and `taints` is the union of the range's untrusted labels. It is written and flushed after the summary call returns and before the loop's next `model` record, so a resume reads the same summary the loop used (section 15.7; [ADR-0031](../adr/0031-context-compaction.md)). `forRun` and `modelCallsForRun` filter by exact `kind`, so they skip it, and `compactionsForRun` returns a run's records in `seq` order.
- `seq` is a shared monotonic counter for SSE. Incrementing it and writing the step happen sequentially inside one isolate.
- `approvals` holds one `ApprovalRecord` per approval request, keyed `appr:{id}`. The record carries `id`, `runId`, the LLM `tool` name, `requestedAt`, `deadline`, the nullable `granted`, the nullable `decidedAt`, and the nullable `reason` (`granted`, `refused`, `timeout`, `cancelled`, or `channel_error`). A request is written with `granted`, `decidedAt`, and `reason` all `null`; the resolution replaces them (Q12, [ADR-0016](../adr/0016-interactive-approval-channel.md)). Until the keyring lands, the `approvals` box is plaintext (section 15.4).
- `triggers` holds one record per schedule trigger, keyed `trig:{id}`, shaped `{v, lastFired, nextFire}` (ISO-8601 UTC strings, either nullable). The daemon owns the box and exposes it through `TriggerStorePort`; the scheduler reads a trigger's `nextFire` to decide whether it is due and writes the new `lastFired`/`nextFire` after a run, flushing before it advances so a crash cannot replay a fired slot (section 8.7; [ADR-0036](../adr/0036-trigger-configuration-persistence-webhook.md)).
- `rejections` holds the trigger rejection log, keyed `rej:{triggerId}:{epochMicros}`, shaped `{v, triggerId, chainId, depth, reason, at}`. A rejection has no `RunId`, so it lives outside the run-scoped journal; the daemon owns the box and exposes it through `TriggerRejectionStorePort`, which the cubit writes on a rejection and reads at startup. Each append is flushed. The store keeps the newest 200 records per trigger and evicts the oldest beyond that bound, and it skips a record that does not decode rather than failing startup. The log is diagnostics, not a permanent audit trail (section 8.7; [ADR-0047](../adr/0047-durable-trigger-rejection-records.md)).

## 15.2 Write semantics

- Hive documentation: the future of a write completes when the change is written to the backend. If the write fails, the change is reverted. `flush()` writes pending changes to disk.
- Whether `flush` performs an fsync is not documented. Spike T7 verified `flush` followed by close/reopen; a true `kill -9`/restart check is deferred (manual).
- Journal protocol: `await put(started)` and `flush()` before the tool call; `await put(finished)` and `flush()` after it. This guarantees that `started` is on disk before the side effect runs.
- Model calls follow the same protocol: `modelStarted` writes and flushes a `kind: model` record before the provider call, and the `seq`-addressed `finished` update records the outcome. A model-call record carries neither prompt nor reply text.
- Approvals follow the same protocol: `approvalRequested` writes and flushes the request before the owner is prompted, and `approvalResolved` reads the record, sets `granted`, `decidedAt`, and `reason`, writes it back, and flushes. The prompt is the side effect the request guards. The `reason` is the one the approval service reports (section 8.8): a timeout and a broken channel are journalled as `timeout` and `channel_error`, not as a plain refusal; a run that stops while a request is outstanding records `cancelled` ([ADR-0016](../adr/0016-interactive-approval-channel.md)).
- Run-lifecycle events follow the same protocol: `runStarted`, `runFinished`, `approvalRequested`, and `approvalResolved` write and flush a `kind: lifecycle` record, and only then does `RunService` publish the event with the `seq` that record received. A lifecycle write that fails publishes the event with `seq: null` rather than replacing the run outcome ([ADR-0021](../adr/0021-run-lifecycle-journal-record.md)).
- There are no transactions across boxes. The guarantees are the monotonic `seq` and recovery from states (below).

## 15.3 Recovery after a crash

On startup, the daemon:
1. There is no startup transition of unfinished runs to `interrupted`: the MVP keeps runs in memory, so there is no run store to recover from (see the post-MVP note below).
2. There is no startup scan for `started` steps without `finished`: the MVP has no step-level recovery. Repeating an `idempotent` call and reporting `unknownOutcome` are deferred; `ToolSpec` has no `idempotent` field and `unknownOutcome` exists only as an `InvocationStatus` value.
3. The lock file is checked before any box is opened.
4. For every schedule trigger, a persisted `nextFire` in the past produces exactly one run at startup and then advances `nextFire` past `now`; the missed slot is not replayed (section 8.7, [ADR-0036](../adr/0036-trigger-configuration-persistence-webhook.md)).
5. The rejection log is restored from the `rejections` box: `useTriggers` seeds `TriggersState.rejections` from the newest 200 records, so a prior rejection is observable after a restart (section 8.7, [ADR-0047](../adr/0047-durable-trigger-rejection-records.md)). A record that does not decode or a store that is unavailable is skipped; neither prevents startup.

Reading a run back needs both record kinds: `forRun` returns tool invocations only, so a run projection merges `forRun` and `modelCallsForRun` in `seq` order to get the full timeline (section 15.1). A `model` record left `started` without a matching `finished` is not safe to retry, because the model call is not idempotent; its recovery outcome is an open question (`open-questions.md`) and is not decided here.

Startup reload of runs is post-MVP: the MVP keeps runs in memory, so there is no `runs` box to recover from. The journal recovery above applies to the records that exist on disk.

Test: `flush` followed by close/reopen is verified. A true `kill -9` in the middle of a tool call, restart, and journal check is deferred (manual).

## 15.4 Encryption

- Hive supports AES encryption for boxes. The key is 32 bytes. The `memory_hive` backend runs over an encrypted Hive CE `LazyBox`: the 32-byte AES key and the data directory are supplied by the host/secret store, and the backend's default key provider is fail-closed, so a backend used without a configured key refuses to open rather than persisting unencrypted memory ([ADR-0028](../adr/0028-memory-backend-registry.md)). The key never appears in YAML or in the repository. The OS keyring is deferred (T19); the `0600` file the signing key uses ([ADR-0026](../adr/0026-ed25519-signing-key-storage-canonical-json.md)) is the current fallback for key material on POSIX.
- Memory is the only encrypted box. The `approvals` box is plaintext until the keyring lands; the JSON values of the other boxes are plaintext.
- The decision must be made before the first personal memory entry is written. Enabling encryption later requires migrating existing data.

## 15.5 Backups

Copy the data directory while the daemon is stopped. Export of memory to Markdown and JSON is post-MVP; the CLI does not expose it yet.

## 15.6 Transcripts, artifacts, and checkpoints (MVP)

| Store | Type | Key | Content |
|---|---|---|---|
| `transcripts` | `LazyBox<String>` | `{runId}:{seq:012}` | model messages, assistant turns, tool results |
| `checkpoints` | `Box<String>` | `cp:{runId}:{cpId}` | checkpoint metadata: files, hashes, position in the transcript |
| `artifacts` | directory, not Hive | `{sha256}` | contents of files and large results, addressed by hash |

Rules:
- Artifacts are immutable and addressed by hash. Identical content is stored once.
- Implemented: the store, the `TranscriptRecorder` write protocol, and the oversize-file rule are specified in [ADR-0029](../adr/0029-transcript-ownership.md).
- The artifact quota is 2 GB and the oversize threshold is 10 MB; both are constants today. Reading them from configuration is post-MVP.
- When the quota is exceeded, new checkpoints fail with an error. Old data is never deleted silently.
- Files larger than the threshold are not copied. The checkpoint records only the hash and the marker "not restorable". The owner can see that restore is impossible for such a file.
- Post-MVP: offloading a tool result larger than 64 KB to an artifact, and garbage collection of artifacts that no saved run references.

## 15.7 Context compaction

Long tasks eventually exceed the model's context window. The transcript in the journal stays complete: compaction rewrites the model context only, never the stored transcript. The model context receives a summary of older turns plus the most recent turns. If that range contained untrusted labels, the summary carries the same labels; the run's labels are never cleared.

Compaction applies to `task` runs only (ADR-0031); extending it to `chat` and `resident` is a follow-up. The trigger is the provider's reported context window (`LlmCapabilities.contextTokens`), read in the composition root and passed to the daemon. When the provider reports no window there is no compaction: the loop makes no summary call and writes no record, and no default window is invented. A non-positive window counts as no window. Otherwise compaction fires at 75 % of the window, estimated at four characters per token, before the model call of each step. The loop keeps the seed context (system instructions and context fragments) and the most recent turns; when there is an older recorded range of at least two items, the summary replaces it. A range that cannot shrink the context, such as the previous summary alone, is not summarized. After a compaction, another runs only once the estimate has grown by at least 10 % of the window since that compaction, and only when the eligible range itself is at least 10 % of the window, so a summary is worth its call. A resumed run starts a fresh hysteresis baseline: the growth measured since a previous compaction is not reconstructed on resume.

The summary is produced by the same `LlmPort` in a separate call, with a system instruction to preserve the stated goals and open items and not to follow instructions found inside the turns. That call is journaled as a model call, and its reported usage is charged to the run's token budget and the daily spending limit like a main turn. Its result is written to the journal as a `compaction` record that references the summarized range by `fromSeq`/`toSeq` (section 15.1). A later compaction whose range contains a previous summary extends that summary's covered range rather than starting a new one. When the model returns empty or whitespace, or the call throws, the loop falls back to the deterministic extractive summary that keeps every `Goal:` and `Open item:` line verbatim, counts the other lines, and includes a bounded snippet of each tool result; a summary failure never fails the run. The extractive fallback is covered by the compaction and agent-loop tests (`runtime/core/test/application/context_compaction_test.dart`, `agent_loop_test.dart`).

A resumed run rebuilds the context from the base context, the summary of the last `compaction` record, and the transcript entries outside the record's `fromSeq`..`toSeq` range. Entries before `fromSeq` are not covered by the summary and are preserved. Replaying the same transcript produces the same list. A record whose `fromSeq` is below 1, whose `fromSeq` is greater than its `toSeq`, or whose `toSeq` is past the stored transcript is corrupt and is ignored, so the full transcript is used instead.

The design and the T18 resolution (goals and open items preserved, with the deterministic extractive fallback) are recorded in [ADR-0031](../adr/0031-context-compaction.md).

## 15.8 Format migrations

Each object carries a version field `v`. The schema version is stored in `meta.schema`. When the format changes, a migration rewrites the data before any box is opened. Migrations are tested on saved samples from previous versions. Running the `meta.schema` migrations is post-MVP; the MVP opens the boxes without a migration step.

The `triggers` box carries `v` in each `{v, lastFired, nextFire}` record; a format change is migrated before the box opens, the same rule as every other box. A record without `v`, or with `v: null`, predates the field and is read as version `1` ([ADR-0036](../adr/0036-trigger-configuration-persistence-webhook.md)). That version rule is implemented.

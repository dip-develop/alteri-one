# 0047. Durable trigger rejection records

- Status: Accepted
- Date: 2026-12-07

## Context

[ADR-0036](0036-trigger-configuration-persistence-webhook.md) resolved the
trigger rejection question (Q24) for the MVP by keeping rejected events in
`TriggersState.rejections`, an observable in-memory log, and deferred a durable
record for one reason: the run-scoped `JournalPort` needs a `RunId`, and a
rejected trigger event has no run. The in-memory log is lost on restart, so a
depth-limit or rate-limit rejection that happened before a crash leaves no
trace. The owner asked for the rejection to survive a restart without giving the
cubit storage or `dart:io` (runtime/core/AGENTS.md, section 8.10 rule 1).

The constraint that shaped ADR-0036 still holds: `runtime/core/domain` is pure
Dart, the application layer holds no storage, and the journal boxes are
run-scoped (`steps`, `approvals`, `meta` — sections 15.1–15.3). A trigger
rejection is not a side effect of a run, so it cannot live in a run's `steps`
records.

## Decision

**A dedicated, bounded `rejections` box.** The daemon opens one
`Box<String>('rejections')` next to `triggers` in `registerTriggerStore` and
exposes it through a narrow `TriggerRejectionStorePort`
(`domain/ports/trigger_rejection_store_port.dart`) with `append`, `recent`, and
`forTrigger`. Each record is keyed `rej:{triggerId}:{epochMicros}` and holds
JSON `{v, triggerId, chainId, depth, reason, at}`; `v` is `1` and a record
without `v` is read as version 1, like the other boxes (section 15.1). The port
is written and flushed per append, the same `Hive.openBox` / `flush()`
durability the trigger store uses (section 15.2), so a rejection reaches the
backend before the admission path returns. Trigger ids are unconstrained, so
the key is only an address: the adapter matches the **decoded** record's
`triggerId`, never a key prefix, because ids such as `a` and `a:b` produce
overlapping prefixes. Two rejections of one trigger within the same
microsecond get an incremented microsecond in the key so a burst cannot
overwrite one.

**Why not the journal.** `steps` is keyed by `RunId` and its readers
(`forRun`, `modelCallsForRun`, `lifecycleAfter`) filter on that prefix. A
rejection has no run, so recording it there would either invent a synthetic run
id, which misstates the run lifecycle, or add a key shape the run-scoped readers
must learn to skip. The `approvals` box already shows the pattern for a
non-run-scoped audit record behind a port
([ADR-0016](0016-interactive-approval-channel.md)); the rejection log follows
it. ADR-0036 chose the journal for *runs* because a run is the unit whose
effects must be ordered and replayed; a rejection has no effects and only needs
to be observable.

**Retention is a bounded ring.** Each trigger keeps its newest
`TriggerRejectionStorePort.retention` (200) rejections; an append past that
bound deletes the oldest of the same trigger, identified by its decoded
`triggerId`. Rejections from different triggers never evict each other. The log
is diagnostics, not a permanent audit trail, so a fixed bound keeps the box
small without a retention job. The bound is declared once on the port and used
by every adapter, so it cannot drift.

**Fail-closed default, fail-open admission.** `configureCore` registers a
fail-closed `TriggerRejectionStorePort`; the daemon replaces it with the Hive
adapter. The cubit's `_reject` emits the in-memory rejection first, then awaits
`append` inside a `try`/`on Object` and swallows a failure. A rejection that
cannot be persisted is still a rejection: the event must not start a run and the
admission path must not throw. On startup `useTriggers` seeds
`TriggersState.rejections` from `recent()` and **merges** the result with any
rejection that arrived while the read was pending; a failed read is swallowed
for the same reason, and the daemon still starts with its in-memory log usable.

## Alternatives

- **Write the rejection to the run-scoped `steps` box with a synthetic
  `RunId`.** Rejected: it fabricates a run that never existed and forces every
  run-scoped reader to filter it out; the run lifecycle record would then
  disagree with the journal.
- **Keep the log in memory only (ADR-0036's MVP).** Rejected for this change: a
  restart erases the reason a webhook or loop was dropped, which is exactly the
  case an owner investigating a missed action needs.
- **Unbounded rejection history.** Rejected: a stuck or hostile webhook sender
  could grow the box without limit. The 200-per-trigger ring bounds it with no
  retention job.
- **Let a failed append fail the admission path (fail-closed persistence).**
  Rejected: the rejection is observability, and the event has already been
  denied by policy. Turning a disk error into a thrown error would change
  admission and could surface as a `500` where a rejection is expected.

## Consequences

- A rejected trigger event (depth limit, rate limit, disabled) survives a
  restart and is seeded into `TriggersState.rejections` on startup
  (section 8.7, section 15.3).
- `runtime/core` gains `TriggerRejectionStorePort`, the `HiveTriggerRejectionStore`
  adapter, and the `rejections` box; `TriggersCubit` gains `useRejectionStore`
  without a constructor dependency, so its injectable registration is unchanged,
  while the generated `injection.config.dart` gains the registration of the new
  port.
- The store is bounded; the old records are gone by design, so the log must not
  be described as an audit trail.
- A store failure is invisible in the state beyond the missing durable record;
  the in-memory log still shows the rejection while the daemon runs.
- This resolves the durable-rejection residual of ADR-0036's Q24. ADR-0036 is
  left unchanged; its decision text stays as the historical record.
- Test: the adapter is verified for round-trip, reopen persistence, a
  versionless record, corrupt-record skipping, the retention bound, per-trigger
  independence, and a trigger id that prefixes another; the cubit is verified to
  persist, to swallow a failing store, to seed on startup, to keep a rejection
  that arrives during the seed, to survive a throwing seed read, and never to
  record an admitted fire.

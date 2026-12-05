# 0036. Trigger configuration surface, persistence, missed-run-at-startup, and webhook HMAC

- Status: Accepted
- Date: 2026-12-05

## Context

M9 adds triggers — event sources that start a run (schedule or webhook) —
`SchedulerBloc`/`TriggersCubit` (section 8.10), the `/v1/triggers` API
(section 16.3), and `service install` across platforms (sections 18.5–18.7).
The specification fixes the *behavior*: a `triggers/*.yaml` file maps a
schedule or a webhook to a profile (section 14.1), it is loaded through the
section 14.3 pipeline, a run missed while the daemon was down produces a single
run at startup, and a webhook verifies an HMAC signature (section 8.7). It
leaves four choices open: the configuration schema and where unknown keys are
rejected, where last-fire/next-fire lives, how a missed run collapses, and the
webhook signature scheme and secret source. The owner approved the choices in
the M9 Step 1 spike (`docs/spikes/m9-triggers-services.md`); this ADR records
them as the design the production code follows.

Two invariants shape the answer. The core must never import an extension
(AGENTS.md invariant 1), so the hand-off from the daemon to the application
layer is a serializable value, not a core object. And the journal's boxes are
append-only or per-record with their own recovery rules (section 15.1–15.3), so
a trigger's mutable `{lastFired, nextFire}` must not be folded into them.

## Decision

**Configuration surface.** `runtime/core` gains a schemantic `$TriggerConfig` /
`$TriggerFile` pair (`config/trigger_schema.dart`, regenerated `.g.dart`)
describing a `triggers/*.yaml` file (section 14.1). A `$TriggerFile` entry sets
`id`, `profile`, **exactly one** schedule source (`cron`, `interval`, or a
`webhook` block), `max_per_hour`, and `enabled` (default `true`); a `webhook`
entry carries a `secret` reference. `additionalProperties: false` on every
object rejects an unknown key at schema validation
([ADR-0015](0015-schemantic-in-core-config-schema.md)). A `TriggerConfigLoader`
(`application/config/trigger_config_loader.dart`) runs the section 14.3
pipeline — substitute `${env:NAME}` → validate → reject unknown keys
(fail-closed) → semantic checks (exactly one schedule source, a present and
valid `cron` expression, a `webhook` with a secret) — and produces core-owned
trigger specs the daemon hands to the application layer, the same hand-off
shape used for `mcp`/`lsp`
([ADR-0034](0034-extension-configuration-delivery.md)).

**Persistence.** Last-fire and next-fire live in a **dedicated `triggers` Hive
box**, owned by the daemon and exposed to the application layer through a
narrow `TriggerStorePort` (read/write one trigger's record, list all). Each
entry is keyed `trig:{id}` and holds JSON `{v, lastFired, nextFire}` (ISO-8601
UTC strings, either nullable). The box opens and flushes with the same
`Hive.openBox` / `box.flush()` pattern the journal uses, so recovery is the
existing one: the lock file is checked before any box opens (section 15.3), and
a write reaches the backend **before** the scheduler advances the next-fire.
`TriggerStorePort` keeps `SchedulerBloc` free of `dart:io` and Hive: the bloc
holds no policy and no storage, it calls the port (section 8.10, rule 1), and
the daemon adapts the port to the box.

**Missed run at startup.** The scheduler compares a trigger's persisted
`nextFire` to `now` on the first tick. When `nextFire` is in the past it starts
**exactly one** run and then advances `nextFire` past `now` (the next matching
cron/interval slot), so the missed slot is never replayed (section 8.7).

**Webhook HMAC.** A webhook request is authenticated with an HMAC-SHA256
signature in the header

```
X-AlteriOne-Signature: sha256=<lowercase-hex HMAC-SHA256(secret, rawBodyBytes)>
```

The comparison is **constant-time**. The secret is supplied host-side from
`${env:NAME}` resolved at load time through the section 14.3 substitute step
and **never appears in YAML, a log, or the model context** (section 17.1,
"Secret leakage into logs or context"). The signature is computed over the
**raw request bytes**, not a re-serialized JSON body, so a proxy or JSON
round-trip cannot change the signed bytes. The `crypto` package is promoted
from the spike's `dev_dependency` to a regular `runtime/core` dependency when
the verifier lands.

**Rejections (Q24).** A trigger event rejected by the depth limit or the
per-trigger rate limit is recorded in `TriggersState.rejections` — observable,
in-memory — for the MVP. The run-scoped `JournalPort` requires a `RunId` that
does not exist before a run starts, so a durable rejection record is deferred
(the same reason the `approvals` box exists for approvals,
[ADR-0016](0016-interactive-approval-channel.md)); the rejection is surfaced to
clients through the `triggers` state topic rather than journalled.

## Alternatives

- **Fold `{lastFired, nextFire}` into an existing box.** Rejected: the journal
  boxes (`steps`, `approvals`, `meta`) are append-only or per-record with their
  own recovery rules (section 15.1–15.3); a mutable per-trigger record is a
  different shape and would break the journal's append-only invariant.
- **A file for last-fire/next-fire.** Rejected: it would duplicate Hive's
  durability/flush guarantees and add a second recovery path; the dedicated box
  is the single source of truth, like the `approvals` box.
- **HMAC over a re-serialized JSON body.** Rejected: it is not byte-exact, so a
  proxy or JSON round-trip could change the signed bytes; the raw request bytes
  are the standard webhook scheme.
- **The secret store/keyring for the HMAC secret.** Deferred (T19): the
  `${env:...}` route is the current mechanism, consistent with `env_allow`
  resolution ([ADR-0033](0033-process-net-host-call.md)); the OS keyring is not
  part of the MVP.
- **Journal a rejected trigger event.** Rejected for the MVP: no `RunId` exists
  before a run starts; `TriggersState.rejections` keeps the rejection observable
  without inventing a run id. Durable rejection records are a residual.

## Consequences

- `runtime/core` (minor) gains `$TriggerConfig`/`$TriggerFile`,
  `TriggerConfigLoader`, `TriggerStorePort` with a Hive `triggers` box, the
  missed-run collapse, the webhook HMAC verifier, and `crypto` as a regular
  dependency; `SchedulerBloc` stays free of `dart:io` and Hive (section 8.10,
  rule 1) and drives the run through a narrow starter port (the run-mode half
  of the design is [ADR-0037](0037-triggered-run-creation-and-service-install.md)).
- The `triggers` box is daemon-owned and flushed before the next-fire advances,
  so a crash cannot replay a fired slot (section 15.3); the lock-file check
  before any box opens is unchanged.
- The HMAC secret is resolved host-side and never enters YAML, a log, or the
  model context (section 17.1); a bad or missing signature is a `401`.
- Backward compatible: an absent `triggers/` directory registers no triggers,
  and an older client that does not know `trigger.state`/`trigger.fired`
  ignores them as `UnknownEvent` (section 10.4 of `contracts.md`).
- Residual: durable rejection records are deferred (Q24); the OS keyring for
  the HMAC secret is deferred (T19). The run-lifecycle `seq` for a triggered run
  follows [ADR-0021](0021-run-lifecycle-journal-record.md); a per-run host for
  loaded extensions remains the residual of
  [ADR-0030](0030-host-call-channel.md).
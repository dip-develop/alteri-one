# M9 Step 1: T20 triggers and services spike

Status: **verified (this container, 2026-12-04).** Records the three
owner-approved design choices for triggers and `service install` before any
production code lands (Steps 2–9): the trigger persistence seam, the webhook
HMAC scheme, and the triggered-run mode, plus the `service install` platform
matrix and the T20 status. The spike is the gate for T20 and the trigger open
checks in `docs/spec/open-questions.md`, and the first acceptance criterion of
`docs/plan/M9.md`. It is the design record ADR-0036 and ADR-0037 were filed
from (both Accepted). The Linux systemd user unit was installed, started, and
verified on the owner's host on 2026-12-22 (issue #217), then torn down; see
the dated section at the end of this file.

## Why

M9 adds triggers — event sources that start a run (schedule or webhook) —
`SchedulerBloc`/`TriggersCubit` (section 8.10), the `/v1/triggers` API
(section 16.3), and `service install` across platforms (sections 18.5–18.7).
The specification fixes the *behavior* (section 8.7: a run missed while the
daemon was down produces a single run at startup; webhooks verify an HMAC
signature) but leaves three choices open. The owner has approved all three; this
note records them with rationale so Steps 2–5 build on a fixed design. The spike
test (`runtime/core/test/spike/m9_triggers_spike_test.dart`) is the evidence that
each choice is implementable, exercised without any production code.

## The three approved decisions

### 1. Trigger persistence: a dedicated `triggers` Hive box behind `TriggerStorePort`

**Choice.** Last-fire and next-fire live in a **new dedicated `triggers` Hive
box**, owned by the daemon exactly like the journal, and exposed to the
application layer through a narrow `TriggerStorePort`. Each entry is keyed
`trig:{id}` and holds JSON `{lastFired, nextFire}` (ISO-8601 UTC strings).

**Rationale.**

- The journal boxes (`steps`, `approvals`, `meta`) are append-only or
  per-approval records with their own recovery rules (section 15.1–15.3); a
  trigger's mutable `{lastFired, nextFire}` is a different shape and must not be
  folded into them. A separate box keeps the journal's append-only invariant
  intact.
- A dedicated box opens and flushes with the same `Hive.openBox` /
  `box.flush()` pattern the journal uses (`hive_journal.dart`), so recovery is
  the existing one: the lock file is checked before any box opens (section
  15.3), and `flush()` reaches the backend before the scheduler advances the
  next-fire.
- `TriggerStorePort` (read/write one trigger's `{lastFired, nextFire}`, list
  all) keeps `SchedulerBloc` free of `dart:io` and Hive: the bloc holds no
  policy and no storage, it calls the port (section 8.10, rule 1). The daemon
  adapts the port to the Hive box, the same hand-off shape used for `mcp`/`lsp`.
- A file was rejected: it would duplicate Hive's durability/flush guarantees and
  add a second recovery path. The box is the single source of truth, like the
  `approvals` box.

**Missed run at startup.** The scheduler compares a trigger's persisted
`nextFire` to `now` on the first tick. When `nextFire` is in the past it starts
**exactly one** run and then advances `nextFire` past `now` (the next matching
cron/interval slot), so the missed slot is never replayed (section 8.7). The
spike proves the collapse with a fixed clock (case b).

### 2. Webhook HMAC: `X-AlteriOne-Signature` over the raw body, secret from `${env:...}`

**Choice.** A webhook request is authenticated with an HMAC-SHA256 signature in
the header

```
X-AlteriOne-Signature: sha256=<lowercase-hex HMAC-SHA256(secret, rawBodyBytes)>
```

The comparison is **constant-time**. The secret is supplied host-side from
`${env:NAME}` resolved at load time and **never appears in YAML** (section 14.3,
step 2; forbidden-glossary "Secrets in YAML"). The `crypto` package is added to
`runtime/core`.

**Rationale.**

- HMAC-SHA256 over the **raw request bytes** (not a re-serialized JSON body) is
  the standard webhook scheme: it is byte-exact, so a proxy or JSON round-trip
  cannot change the signed bytes. The `sha256=` prefix and lowercase hex match
  the common `X-*-Signature` convention.
- A constant-time compare (`diff |= a[i] ^ b[i]`) avoids leaking the expected
  signature through timing; the spike's `_verify` models it (case c).
- The secret is resolved from the environment at config load through the existing
  `substituteEnvRefs` / `${env:NAME}` pipeline (section 14.3), so it never enters
  YAML, the repository, a log, or the model context (section 17.1, "Secret
  leakage into logs or context"). The secret store/keyring is deferred (T19); the
  `${env:...}` route is the current mechanism, consistent with `env_allow`
  resolution (ADR-0033).
- `crypto` is added as a **dev_dependency** for this spike only. Step 5 promotes
  it to a regular dependency when the webhook verifier lands; the version
  (`crypto ^3.0.8`) is the one already resolved transitively in the workspace.

### 3. Triggered-run mode: follow the trigger profile's mode, default `resident`

**Choice.** A triggered run follows the **trigger profile's mode**, defaulting to
`RunMode.resident`. This is delivered by a new optional `RunCreateRequest.mode`
field (default `RunMode.task`, so the existing HTTP `POST /v1/runs` behavior is
unchanged). The scheduler's `TriggerRunStarter` passes the profile's mode; a
profile that does not set one yields `resident` for a triggered run.

**Rationale.**

- Section 8.7 / the glossary define `resident` as the triggered mode, but a
  trigger may legitimately drive a `task` profile (a one-shot job on a cron).
  Tying the mode to the profile keeps the profile the single place that declares
  how it runs, and avoids a second hardcoded mode.
- Today `RunRegistry.createRun` hardcodes `RunMode.task`
  (`run_registry.dart`, line ~128). The optional `RunCreateRequest.mode`
  (default `task`) threads the mode through without changing the wire format or
  the default path; the scheduler supplies `resident` (or the profile's mode).
- Defaulting the *request* field to `task` keeps every existing caller
  byte-identical; only the triggered path opts into `resident`. The mode decision
  is recorded here and in ADR-0037 (Step 11).

## Trigger configuration field set

A `triggers/*.yaml` file (section 14.1) is a mapping with a `triggers` list; each
entry sets:

| Field | Meaning |
|---|---|
| `id` | stable trigger id, key of the `trig:{id}` box entry |
| `profile` | the profile the trigger starts a run in |
| `cron` **or** `interval` **or** `webhook` | exactly one schedule source |
| `max_per_hour` | per-trigger rate limit (section 8.7) |
| `enabled` | enable/disable flag (default `true`); `PATCH /v1/triggers/{id}` toggles it |

A `webhook` entry carries a `secret` reference (`${env:NAME}`), resolved
host-side; a `cron`/`interval` entry carries the schedule expression. The loader
(Step 2) runs the section 14.3 pipeline — substitute, validate, reject unknown
keys (fail-closed), reject a missing/invalid `cron` or a `webhook` without a
secret — and rejects an entry with zero or more than one schedule source. The
spike proves the pipeline order and the unknown-key reject with a minimal inline
shape check (case a); the full schemantic `$TriggerConfig` is Step 2.

## `service install` platform matrix

`alterione service install | uninstall | status` (sections 18.5–18.7) is
selected by platform; the command never imports the core and never runs as root
(Step 9). The composition root (`alteri_one_bin.dart`) passes the resolved
config/data paths and an injectable runner, the same seam the Windows path
already uses (`service_command.dart`, `CommandRunner`).

| Platform | Unit / task | Location | Enable command | Notes |
|---|---|---|---|---|
| Linux (local) | systemd **user** unit | `~/.config/systemd/user/alterione.service` | `systemctl --user enable <unit>` | `WantedBy=default.target`, `Restart=on-failure`, `TimeoutStopSec=30` (section 18.5) |
| Linux (remote) | systemd **system** unit | `/etc/systemd/system/alterione.service` | `systemctl enable <unit>` | adds `User=alterione` and `WantedBy=multi-user.target` (section 18.6) |
| macOS | launchd **LaunchAgent** | `~/Library/LaunchAgents/com.alterione.daemon.plist` | `launchctl load -w <plist>` | `KeepAlive` + `RunAtLoad` (section 18.5) |
| Windows | Task Scheduler logon task | (Task Scheduler) | `schtasks /Create /TN AlteriOne /SC ONLOGON /RL LIMITED /F /TR "alterione serve"` | **already done in M4**; manual gate (T20, section 18.7) |

On an unsupported platform the command reports and exits 0. The spike generates
the systemd unit and the launchd plist to a temp dir and asserts each platform's
install command line as strings — no `systemctl`/`launchctl`/`schtasks` is
invoked (case d). Step 9's test asserts the same without invoking the real tool.

## T20 status (Windows stop without SIGTERM)

**Partly done in M4.** The Windows stop path and the directory mapping are
implemented and unit-tested on Linux:

- the daemon listens on a local IPC endpoint (`StopSignal` in the core); the
  first connection runs the same section 18.2 graceful shutdown, and the bound
  port is written to `<data>/alterione.stop.port` for a stop helper to discover
  (section 18.7);
- `HomePaths.resolveWindows` / `fromWindowsEnvironment` implement the
  `%APPDATA%` (config) / `%LOCALAPPDATA%` (data, cache) mapping, selected by
  `HomePaths.fromPlatform` on Windows (section 18.7, T20).

**Remaining (manual gate).** The `schtasks` registration itself cannot run in
CI; the owner runs `alterione service install` and verifies the task with the
checklist in section 18.7. Step 8 exercises the IPC stop path and Step 9 keeps
the Windows branch; the Task Scheduler registration stays a manual gate. The
spike records this status; it does not change it.

## The spike test

`runtime/core/test/spike/m9_triggers_spike_test.dart` is self-contained and
deterministic (fixed clock, fixed secret, fixed body). Four cases, one per
property:

| Case | Proves |
|---|---|
| (a) | a `triggers/daily.yaml` with a `cron` and a `webhook` trigger flows through substitute → validate → unknown-key-reject, reusing the real `substituteEnvRefs`; a missing env var is reported by name; an unknown trigger key is rejected |
| (b) | the next fire time of `0 9 * * *` is computed from an injected clock, and a run missed while the daemon was down collapses to exactly one run at startup (the missed slot is not replayed) |
| (c) | HMAC-SHA256 over a raw body (`Hmac(sha256, secret)`), lowercase hex, verifies; a missing signature, a tampered body, and a wrong secret are all rejected (constant-time compare) |
| (d) | a systemd user unit and a launchd plist are generated to a temp dir and the `service install` command line is asserted for Linux, macOS, and the Windows `schtasks` branch — string generation only |

Run with `flutter pub run test test/spike/m9_triggers_spike_test.dart` in
`runtime/core` (in this container `dart test` hits the workspace Flutter wall;
that is a known environment issue, not a test failure).

## What this does not do

This is a spike and design record only. It does **not** implement the trigger
configuration schema/loader (Step 2), `SchedulerBloc`/`TriggersCubit` and the
`TriggerStorePort`/Hive box (Steps 3–4), the webhook route (Step 5), the
`/v1/triggers` API (Step 6), or `service install` for Linux/macOS (Step 9). It
does not touch `PolicyGate`, taint labels, or any `.g.dart` file. The `crypto`
dev-dependency added to `runtime/core/pubspec.yaml` is for the spike; Step 5
promotes it to a regular dependency. The formal ADRs (ADR-0036, ADR-0037) are
filed and Accepted.

## Artifacts

- Test: `runtime/core/test/spike/m9_triggers_spike_test.dart`
- Spec: `docs/spec/domain.md` §8.7/§8.10, `docs/spec/security.md` §17.1,
  `docs/spec/api.md` §16.3, `docs/spec/deployment.md` §18.5–18.7,
  `docs/spec/prompts-config.md` §14.1/§14.3, `docs/spec/storage.md` §15.1/§15.3
- Open checks: `docs/spec/open-questions.md`, T20 and the trigger open checks
- Plan: `docs/plan/M9.md`, Step 1
- ADRs: ADR-0036 (trigger configuration surface + persistence +
  missed-run-at-startup + webhook HMAC) and ADR-0037 (triggered/`resident` run
  creation and `service install` across platforms), both filed and Accepted

## Linux systemd user unit — verified then torn down (2026-12-22, issue #217)

Issue #217 asks for the systemd unit to be installed and started on Linux. This
host has a usable systemd user session (`ps -p 1` → `systemd`;
`systemctl --user status` works; `XDG_RUNTIME_DIR=/run/user/1000`), so the gate
was run for real and **torn down afterwards**: the unit was stopped, disabled
and removed, and every directory the run created was deleted. The host is as it
was found.

**Environment:** owner host, `Linux DM-PC 7.3.10-1-cachyos #1 SMP PREEMPT_DYNAMIC
Sun, 20 Dec 2026 19:07:54 +0000 x86_64 GNU/Linux`; Dart SDK 3.14.2 (stable) on
`linux_x64`. Binary: the minimal personal build
(`dart run runtime/bin/bin/alterione.dart build distributions/minimal`, exit 0;
bundle at `build/distributions/minimal/build/bundle/bin/main`, AOT via
`dart build cli`). `serve` fails closed without a model provider, so a local
`llama-server` 1.1.0-dev was started with `chista-2b-Q4_K_M.gguf` (CPU-only) on
port 8123 purely as boot infrastructure for the provider probe — **not** an M3
conformance run; it was stopped after the gate.

### Command sequence and results

| Step | Command | Result |
|---|---|---|
| install | `<bundle>/bin/main service install` | exit 0; wrote `~/.config/systemd/user/alterione.service`, ran `systemctl --user enable` (`service: install ok (…)`) |
| deviation | patched `ExecStart` to the absolute bundle path | required: the generated unit ships the bare `alterione serve`, which resolves through PATH; systemd user units do not put `~/.local/bin` or a build dir on PATH. The generator's own comment recommends passing a full path; no CLI flag exposes it yet (follow-up candidate) |
| first start | `systemctl --user start alterione` | **failed**: `status=226/NAMESPACE`, restart loop — `Required path '/home/dimoshka/.cache/alterione' not found while mounting`. The generated unit lists `ReadWritePaths=%h/.local/share/alterione %h/.config/alterione %h/.cache/alterione`, and `ReadWritePaths=` requires the directories to exist at start; on a fresh host they do not (follow-up candidate: `StateDirectory=` or an install-time `mkdir`) |
| after creating the three app dirs | `systemctl --user restart alterione` | **active (running)**; `Main PID … (dart:libdartaot)`; cgroup `Memory: 6.8M (max: 2G …)`; `/proc/<pid>/statm` idle RSS 14.0 MB |
| daemon came up | `journalctl --user -u alterione` | `alterione: serving on port 40269` and `alterione: extension trust: none (loaded extensions are rejected)` |
| teardown | `systemctl --user stop`; `<bundle>/bin/main service uninstall`; `systemctl --user daemon-reload` | stop exit 0; uninstall exit 0 (`service: uninstall ok`); `systemctl --user status alterione` → `Unit alterione.service could not be found.`; no leftover symlink in `default.target.wants` |
| host cleanup | removed `~/.config/alterione`, `~/.local/share/alterione`, `~/.cache/alterione` (none existed before the run), stopped llama-server | health endpoint unreachable afterwards |

Verbatim status while active:

```
● alterione.service - AlteriOne daemon
     Loaded: loaded (/home/dimoshka/.config/systemd/user/alterione.service; enabled; preset: enabled)
     Active: active (running) since Tue 2026-12-22 16:53:28 CET; 3s ago
   Main PID: 31291 (dart:libdartaot)
      Tasks: 5 (limit: 37589)
     Memory: 6.8M (max: 2G, available: 1.9G, peak: 7.2M)
```

### Findings worth a follow-up

1. The generated unit's `ReadWritePaths=` fails on a fresh host (`226/NAMESPACE`
   restart loop) because the app directories do not exist yet; the unit or the
   install path should create them (or use `StateDirectory=`).
2. `service install` has no way to pass the binary's full path as the serve
   command, so a non-PATH installation needs a manual unit edit.

### What this does not do

It does not verify the remote system-unit path (`/etc/systemd/system`, requires
root), macOS launchd, or Windows `schtasks` — those remain manual per-OS gates
(T20). It is not an M3 conformance run and does not check any issue #217 box;
the boxes are checked when the evidence PR merges.

### Artifacts

- Spike: this file; script companion for the build/measure layers:
  `docs/spikes/m4-aot-metrics.sh`
- Spec: `docs/spec/deployment.md` §18.5–18.7; plan: `docs/plan/M9.md`
- Open check: `docs/spec/open-questions.md`, T20
- Issue: #217 ("systemd unit installed and started on Linux")

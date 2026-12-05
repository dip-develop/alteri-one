# 0037. Triggered run creation and cross-platform service install

- Status: Accepted
- Date: 2026-12-05

## Context

Two M9 behaviors were not fixed by the specification and were settled in the
M9 Step 1 spike (`docs/spikes/m9-triggers-services.md`, decisions 3 and the
`service install` matrix).

**Triggered-run mode.** A trigger starts a run, but section 8.7 / the glossary
name `resident` as the triggered mode without saying whether a triggered run is
*always* `resident` or follows its trigger profile. Today
`RunRegistry.createRun` hardcodes `RunMode.task`
(`infrastructure/daemon/run_registry.dart`), and the REST `RunCreateRequest`
carries no mode, so `POST /v1/runs` is `task`-only. A trigger that drives a
one-shot `task` profile is legitimate, so the mode cannot be a second
hardcode.

**`service install` across platforms.** Sections 18.5–18.7 describe a systemd
user unit (Linux local), a system unit under a dedicated user (Linux remote), a
launchd LaunchAgent (macOS), and the Task Scheduler logon task (Windows,
[ADR-0009](0009-windows-logon-task.md)). Before M9 the CLI's
`service_command.dart` only built the Windows `schtasks` line. The command must
not import the core (AGENTS.md invariant 1; `runtime/cli` depends on
`contracts`/`client`, not `core`), must never run the *user* unit as root, and
must exit 0 on an unsupported platform.

## Decision

**Triggered-run mode follows the profile, default `resident`.** A new optional
`RunCreateRequest.mode` (default `null`, read as `RunMode.task`) threads the
mode through the existing request, so `POST /v1/runs` is byte-identical for
every existing caller. `TriggerRunStarterPort` — the narrow port the scheduler
calls — supplies the trigger profile's mode, and `RunRegistry.createRun`
resolves `request.mode ?? RunMode.task` instead of hardcoding `task`, so the
hardcoded mode is removed. A profile that does not set a mode yields `resident`
for a triggered run; a profile that sets `task` yields a one-shot `task` run.

**`service install | uninstall | status` matrix.** The command is a pure
generator: it writes the platform unit file and builds the enable/disable
command line, then runs that line through an injected runner (the same seam the
Windows path already uses). The composition root (`alteri_one_bin.dart`) passes
the resolved config/data paths and the runner; the command never imports the
core. The platform is selected at runtime:

| Platform | Unit / task | Location | Enable command | Notes |
|---|---|---|---|---|
| Linux (local) | systemd **user** unit | `~/.config/systemd/user/alterione.service` | `systemctl --user enable <unit>` | `WantedBy=default.target`, `Restart=on-failure`, `TimeoutStopSec=30` (section 18.5); never as root |
| Linux (remote) | systemd **system** unit | `/etc/systemd/system/alterione.service` | `systemctl enable <unit>` | adds `User=alterione` and `WantedBy=multi-user.target` (section 18.6); requires root |
| macOS | launchd **LaunchAgent** | `~/Library/LaunchAgents/com.alterione.daemon.plist` | `launchctl load -w <plist>` | `KeepAlive` + `RunAtLoad` (section 18.5) |
| Windows | Task Scheduler logon task | (Task Scheduler) | `schtasks /Create /TN AlteriOne /SC ONLOGON /RL LIMITED /F /TR "alterione serve"` | kept from M4; manual gate (T20, section 18.7) |

On an unsupported platform the command reports and exits 0. The Windows
Task Scheduler **registration** stays a manual per-OS gate (T20): `schtasks`
cannot run in CI, so the owner runs `alterione service install` and verifies
the task with the section 18.7 checklist.

## Alternatives

- **Always `RunMode.resident` for a triggered run.** Rejected: a trigger may
  legitimately drive a `task` profile (a one-shot job on a cron); tying the mode
  to the profile keeps the profile the single place that declares how it runs.
- **A separate `startTriggeredRun` that bypasses `RunCreateRequest`.** Rejected:
  it would duplicate the request path and leave the hardcoded `RunMode.task` in
  `createRun` for every other caller; the optional field removes the hardcode
  for all callers and keeps the wire format unchanged.
- **A single cross-platform service abstraction.** Rejected for the MVP: the
  four platforms use genuinely different unit formats and enable commands; a
  per-platform branch selected at runtime is smaller and testable as string
  generation without invoking `systemctl`/`launchctl`/`schtasks`.
- **Run the Linux user unit as root.** Rejected: the user unit must never run as
  root (section 18.5); only the remote system unit requires root, and it runs
  under `User=alterione`.

## Consequences

- `packages/contracts` / the REST `RunCreateRequest` (minor) gain the optional
  `mode` (default `task`); `runtime/core`'s `RunRegistry.createRun` resolves
  `request.mode ?? RunMode.task` and `TriggerRunStarterPort` supplies the
  profile's mode, so the hardcoded `RunMode.task` is gone. A triggered run is
  `resident` unless its profile says otherwise; `POST /v1/runs` is unchanged.
- `runtime/cli` (minor) `service_command.dart` generates the systemd user unit,
  the systemd system unit, the launchd plist, and the `schtasks` line, selected
  by platform; the command never imports the core and never runs the user unit
  as root; an unsupported platform reports and exits 0.
- Backward compatible: an older client that sends no `mode` keeps `task`; the
  new platform branches are additive to the existing Windows behavior.
- Residual: the Windows Task Scheduler registration remains a manual per-OS gate
  (T20, section 18.7). The run-lifecycle `seq` for a triggered run follows
  [ADR-0021](0021-run-lifecycle-journal-record.md); the trigger configuration,
  persistence, and webhook HMAC are
  [ADR-0036](0036-trigger-configuration-persistence-webhook.md); the run-scoped
  host the extension sees is [ADR-0030](0030-host-call-channel.md) and the
  configuration delivery it reads is
  [ADR-0034](0034-extension-configuration-delivery.md); the run-scoped
  workspace root is [ADR-0035](0035-run-scoped-workspace-root-accessor.md); the
  host process/net capability the service and servers rely on is
  [ADR-0033](0033-process-net-host-call.md).
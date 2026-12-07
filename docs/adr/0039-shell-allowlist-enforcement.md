# 0039. Shell allowlist enforcement

- Status: Accepted; superseded in part by 0042 (empty allowlist is fail-closed); risk downgrade post-MVP (0053)
- Date: 2026-12-05

## Context

ADR-0030 gave the `workspace` extension a `shell` host-call but deferred the
shell allowlist: every command was `Risk.destructive` and denied unless the
extension held `host.shell`. `docs/spec/task-mode.md` section 29.1 later
specified that a profile may configure `shell_allowlist` (for example
`["dart","test"]`) and that only allowlisted argv prefixes run. The code now
implements that gate, but the decision lived only in the specification text and
in code comments.

Two boundaries need a recorded decision: whether an empty `shell_allowlist`
disables shell or permits everything, and where the prefix check runs relative
to the permission check and the side effect.

## Decision

`shell_allowlist` is a profile `task` setting: a list of argv prefixes. The run
scope grants `host.shell` to the built-in `workspace` extension only when the
list is non-empty. An empty list means shell is **not** granted, so a command
fails the permission check before anything else runs.

When the list is non-empty, `HostApi` gates the command at the host boundary:
`_checkAllowlist` admits an argv only when some entry is an exact,
element-wise, case-sensitive prefix of it, so `["dart","test"]` admits
`dart test -r expanded` but not `dart testx` or `dart run test`. The check runs
after the `host.shell` permission check and the argv metacharacter validation,
and before the host-effect journal record or `Process.start`, so a rejected
command never reaches the effect. A permitted command still runs with
`Risk.destructive`; the risk downgrade to `write` remains deferred.

The `HostApi` default of an empty `shellAllowlist` is allow-any for a direct
caller that constructs the type itself. Production does not rely on that
default: the daemon scope (`RunHostScope` / `workspaceHostApproval`) grants
`host.shell` only when the profile's allowlist is non-empty, so an empty list
still disables shell end to end.

## Alternatives

- **Treat an empty allowlist as allow-any at the permission layer.** Rejected:
  a profile that omits `shell_allowlist` would silently enable every command,
  contradicting section 29.1's "shell is disabled unless configured".
- **Check the allowlist in the extension.** Rejected: the extension is
  untrusted, and the gate must sit on the host side of the call channel
  (ADR-0030).
- **Match argv with a glob or substring.** Rejected: a loose match would admit
  unintended commands (`dart testx`, a flag that changes another tool's
  behavior). An element-wise prefix is the smallest, auditable rule.
- **Downgrade a permitted command to `write` now.** Deferred: the risk change is
  a separate decision and is not needed for the allowlist to be useful.

## Consequences

- A task profile with a non-empty `shell_allowlist` can run only its listed
  commands; omitting the list leaves shell forbidden.
- The gate is fail-closed before the journal record and the process start, so a
  rejected command produces no side effect and no host-effect record.
- `shell` stays `Risk.destructive` and still needs `host.shell`, which the run
  scope grants only with a non-empty allowlist; the risk downgrade remains
  open (ADR-0030).
- Directly constructed `HostApi` instances keep their allow-any empty-list
  behavior; this is a test and embedding seam, not the production path.
- Verified by the shell-allowlist host tests and the profile/run-scope tests.

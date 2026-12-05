# 0042. Empty shell allowlist is fail-closed

- Status: Accepted
- Date: 2026-12-05

## Context

ADR-0039 recorded the shell allowlist gate and, in its decision text, kept an
empty `shellAllowlist` allow-any for a caller that constructs `HostApi` itself:
"Production does not rely on that default". The daemon path is safe because the
run scope grants `host.shell` only for a non-empty profile allowlist, but the
default leaves a gap: any embedding, test harness, or future composition root
that builds `HostApi` directly with no allowlist runs every command.

`docs/spec/task-mode.md` section 29.1 says shell is disabled unless the profile
configures `shell_allowlist`. A host boundary that allow-anything on an empty
list contradicts that reading, and "the caller is trusted" is the kind of
assumption that decays as new callers appear.

## Decision

`HostApi.shellRun` is fail-closed when `shellAllowlist` is empty. `_checkAllowlist`
throws `ShellRejectedException` (`shell is disabled: shell_allowlist is empty`)
after the `host.shell` permission check and the metacharacter validation, and
before any host-effect journal record or process start. A direct caller that
builds `HostApi` without an allowlist therefore cannot run anything; enabling
shell always requires an explicit, non-empty list. This supersedes ADR-0039's
empty-list allow-any clause; the rest of ADR-0039 stands.

## Alternatives

- **Keep allow-any for direct callers and rely on the run-scope grant.**
  Rejected: it makes the safety property depend on every future caller wiring
  the grant correctly, which is exactly the assumption this decision removes.
- **Require a non-empty allowlist in the `HostApi` constructor.** Rejected: an
  empty list is a meaningful, legitimate state (shell disabled), and throwing at
  construction would break composition roots that build the host before a
  profile is known. Refusing the call is the right granularity.
- **Gate only in the extension.** Rejected: the extension is untrusted, so the
  check must sit on the host side (ADR-0030).

## Consequences

- An empty allowlist now means "shell disabled" at both layers: the run scope
  grants no `host.shell`, and the host refuses the call as defense in depth.
- Tests that exercise the metacharacter and prefix paths must pass an explicit
  allowlist; a `HostApi` with the default empty list rejects every command.
- The rejection is an `invalid_request` host error before any side effect, so
  no journal effect record or process is produced.
- Verified by the shell-allowlist host tests, including the empty-list refusal,
  and by the profile/run-scope grant tests.

# 0043. Extension load risk admission

- Status: Accepted
- Date: 2026-12-05

## Context

A profile's `tool_risks` entry may raise a tool's declared risk but never
lower it, and `Profile.validateToolRisks` rejects a profile that tries
([ADR-0015](0015-schemantic-in-core-config-schema.md), section 14.3 of
`docs/spec/prompts-config.md`). The check needs the declared risk of every tool
it covers.

A built-in tool's risk is known at daemon start, so the daemon validates the
profile against the built-ins then. A loaded AOT extension registers its tools
after start, so its declared risks are unknown at that point. Before this ADR,
such a rule passed silently and `effectiveRisk` still kept the declared risk at
run time, but the owner saw no error for a rule that could never apply.

`ProfileReader` gives the registry the profile at load time. The daemon profile
is fixed for its lifetime, so a later read cannot discover a changed rule; the
admission decision is therefore final for that process.

Issue #174's attempt was committed as `105597b` on the #174 branch and reverted
there by `ff2489b`; `main` never contained the awaitable-load design. It made
`:load` awaitable through a waiter map keyed by extension id, and a duplicate
waiter could hang, a close race could leak a process, and a throw after
registration could leave an extension partly served. Issue #175 is the
replacement.

## Decision

Admission happens inside `ExtensionsBloc._spawn`, after the transport handshake
and the existing manifest checks, and before `_register`. It builds the
declared risks from the manifest (`declaredToolRisks`: every provided tool keyed
`{extId}.{name}`), calls `Profile.validateToolRisks`, and on a
`ConfigurationException` kills the module and throws `ExtensionRejected`. The
load handler reports `crashed`; no loaded extension, approval, host API,
memory backend or event subscription is created, and no tool is served.

- **Load stays non-blocking.** `:load` returns the intended state at once and
  the admission settles asynchronously; a rejected load appears as `crashed` in
  `GET /v1/extensions`.
- **`Risk.external` is the declared risk** of every loaded tool until the
  manifest carries a per-tool risk (`docs/plan/M5.md`, Step 2).
- **`ProfileReader` is read at spawn time**, so the injectable graph's
  registration order does not decide whether the check runs.
- **Crash-restart re-enters `_spawn`**, so a restarted extension passes the same
  admission point.
- **A rejection is a crash.** No new lifecycle state is added; `crashed` already
  means "not registered, not serving".

## Alternatives

- **Awaitable `load` with a waiter map.** The #174 design (`105597b`): `:load`
  waits for the spawn result through a map of completers. Rejected: the map
  raced with unload and close, and the handler had to reach across the bloc
  boundary, which the revert removed.
- **Validate after `_register`, then roll back.** Rejected: the registry would
  hold and serve the extension between registering and rolling back, so a
  lowering rule would still leak a started tool to the host API and to state
  observation.
- **Per-tool risk in the manifest now.** Rejected for this change: it changes
  the manifest contract and the signing payload, and the deferral in
  `docs/plan/M5.md` keeps it out of scope. The `{extId}.{name}` key and the
  `Risk.external` default leave room for it.
- **A new `rejected` lifecycle state.** Rejected: it adds a state to the API,
  the clients and the tests for one cause, while `crashed` already means the
  module was killed and nothing is registered.

## Consequences

- A rule that would lower a loaded tool's risk fails fast at load instead of
  being silently ignored; the load is rejected and the module is killed.
- The rejection reason is not carried in the HTTP response: `:load` returns
  `200` with the intended state, and the settled `crashed` in
  `GET /v1/extensions` is all the API shows.
- A corrected rule needs a daemon restart: the profile is static for the
  process, and the duplicate-id guard blocks reloading the same id after a
  rejection.
- A future profile hot-reload is covered automatically, because admission reads
  the profile at spawn time rather than at daemon start.
- The admission is verified in `extensions_bloc_test` (a lowering rule rejects
  the load and registers nothing) and `extension_tool_risk_test` (the key shape
  and the `Risk.external` default).

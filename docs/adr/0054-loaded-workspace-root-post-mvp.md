# 0054. Loaded-extension `workspaceRoot()` stays null (post-MVP)

- Status: Accepted
- Date: 2026-12-07

## Context

[ADR-0035](0035-run-scoped-workspace-root-accessor.md) added
`ExtensionContext.workspaceRoot()`. A built-in extension resolves it from the
ambient `RunHostScope`; a loaded extension returns `null`, deliberately
fail-closed. M7 postponed the loaded-mode workspace root, and issue #218 batch B8
records that deferral as an explicit post-MVP decision.

Delivering the run's root to a loaded AOT module needs a new frame or host
operation in `packages/contracts` and a matching accessor or operation in
`packages/sdk` — both public packages, so each change is a minor version and a
contract addition — plus host-side routing from the call's run scope
(ADR-0048). There is also no supported loaded consumer: loaded-mode MCP and LSP
are unsupported because their `register` is configuration-dependent
(`docs/spec/extensions.md` section 11.6), so the one extension that reads the
root, `lsp`, cannot run loaded. Adding the accessor would deliver a root to no
supported loaded consumer.

## Decision

A loaded extension's `workspaceRoot()` stays `null` post-MVP. Fail-closed is the
designed behavior, not a missing implementation: the loaded context has no root
until a frame or host operation explicitly carries one for the calling run, and
a loaded extension that needs a root must refuse rather than guess.

The revisit trigger is a loaded consumer that needs the run root becoming
supported — for example loaded-mode LSP or MCP. Then a new ADR specifies an
explicit frame/op and SDK surface, with the root granted per call from the
calling run's scope (ADR-0048), `null` outside a run, and an error when two runs
are open on one loaded extension. Until then no contract change is made.

## Alternatives

- **Add a root field to an existing host-request frame.** Rejected: the current
  frames carry file, process, and network operations; the root is a per-run
  property of every call, not a field of one operation, and coupling it to an
  unrelated frame makes the contract harder to version.
- **Pass the root at load time.** Rejected by ADR-0035: a loaded module
  registers once and serves every run, so a load-time root is stale or absent
  for later runs.
- **Derive the root from the current directory or the config directory.**
  Rejected: the wrong root would confine an operation to the wrong place; the
  fail-closed `null` is safer than a plausible guess.
- **Return the daemon's data directory.** Rejected: it is not the run's
  workspace root and would widen file access in the loaded path.

## Consequences

- `docs/spec/extensions.md` and the M7 plan point here; the decision text of
  ADR-0035 is unchanged and only its status metadata records the refinement.
- No `packages/contracts` or `packages/sdk` change and no version bump.
- A loaded `lsp` extension still refuses operations that need a root; the
  built-in path is unaffected.
- A future implementation must add the frame/op, the SDK accessor, the per-run
  grant, and tests for `null` before and after a run and for attribution when
  two runs are open (ADR-0048).
- Verified by `docs_check` only; this is a documentation decision.

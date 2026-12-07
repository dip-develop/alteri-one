# 0053. Shell risk downgrade for allowlisted commands is post-MVP

- Status: Accepted
- Date: 2026-12-07

## Context

[ADR-0039](0039-shell-allowlist-enforcement.md) implemented the profile
`shell_allowlist` gate and [ADR-0042](0042-empty-shell-allowlist-fail-closed.md)
made an empty list fail-closed. A command that matches an allowlisted argv
prefix still runs at `Risk.destructive` (`docs/spec/task-mode.md` section 29.1),
and the downgrade to `write` was left deferred. Issue #218 batch B8 records that
deferral as an explicit post-MVP decision instead of an open item; batch B9 is
conditional on it staying in scope.

`PolicyGate.decide` receives the tool name, its declared `Risk`, the run's
taints and capabilities — not the tool-call arguments (`docs/spec/domain.md`
section 8.2). A tool's risk is fixed once on its `ToolSpec`. A per-command
downgrade therefore needs the gate to evaluate the argv at decision time. The
argv is supplied by the model, so that makes model-provided data a decision
input and moves the decision point that invariant 3 ("only `PolicyGate` decides
whether a tool runs") relies on. That is a security decision for the owner, not
a side effect of the allowlist gate.

The allowlist already removes the class of risk that motivated the downgrade:
only an exact, element-wise, case-sensitive argv prefix the owner configured
runs, checked host-side after the permission check and before the journal
record or process start (ADR-0039/0042). The residual is approval friction under
a profile's `destructive` rule, not an unguarded command.

## Decision

The downgrade is post-MVP. An allowlisted command keeps `Risk.destructive` and
the profile's rule for `destructive` applies; the host-side allowlist is the
only argument-dependent control, and it stays where it is. No per-argument risk
is computed, and batch B9 does not start.

The revisit trigger is an owner-approved change to the `PolicyGate` decision
point so that it can see tool-call arguments. That change refines the decision
point itself, not just policy configuration. Once it exists, a per-command risk
can be derived from the same argv prefix match the host gate already performs,
and a new ADR records the rule; ADR-0039 and ADR-0042 stay unchanged.

## Alternatives

- **Downgrade from the host-side allowlist result.** Rejected: the decision
  would be split across `PolicyGate` and the host API, and invariant 3 keeps one
  gate as the decision maker.
- **Declare `workspace__shell` as `write` globally.** Rejected: the declared
  risk is read before the argv is known, so every shell call — including one
  that would fail the allowlist — would be treated as `write`, weakening the
  gate instead of narrowing it.
- **Keep `destructive` but auto-approve allowlisted commands.** Rejected: that
  is an approval-policy change that still needs the argv at decision time, so it
  depends on the same owner-approved change without being simpler.
- **Leave the downgrade deferred in ADR-0039 only.** Rejected: issue #218
  acceptance asks for an explicit post-MVP decision, and B9 must know whether it
  starts.

## Consequences

- `docs/spec/task-mode.md` section 29.1 and the M6 plan point here; the decision
  text of ADR-0039 and ADR-0042 is unchanged, and ADR-0039's status metadata
  records the refinement.
- No code change. An allowlisted command still needs a profile rule that permits
  `destructive` (an interactive run asks; a tainted run denies it).
- B9 stays conditional and not started; if the owner later approves the
  decision-point change, the checkpoint-before-`write` rule already covers a
  command at either risk.
- Verified by `docs_check` only; this is a documentation decision.

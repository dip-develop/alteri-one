# 0056. Approval input is exposed on the approvals route under `read.io`

- Status: Accepted
- Date: 2026-12-16

## Context

The M10 acceptance criterion says an approval card shows the tool, the input in
readable form, and the server deadline. Before M10 Batch 4 no REST payload
carried the tool input: `GET /v1/approvals` returned `id`, `run_id`, `tool`,
and `deadline`, and the `approval.requested` SSE event carried only the ids and
the tool name. The owner must see what they are approving, so the input has to
reach the client; at the same time section 16.2 of `docs/spec/api.md` reserves
tool input to the `read.io` scope as personal data.

## Decision

`GET /v1/approvals` carries an additive `input` field: the pending tool input
as a JSON object, or `null` when the caller's token does not grant `read.io`.
The route still requires `read` to list, and `POST /v1/approvals/{id}` still
requires `approve`. The input is held in memory with the pending approval
only: it is not journalled, not carried by the `approval.requested` event, and
not part of an extension's state observation, so a token without `read.io`
cannot read it from the stream either. `alteri_one_client` 0.3.0 adds the
additive `input` field to `ApprovalRequestView` (`Object?`).

## Alternatives

- **Return the input for any `read` token.** Rejected: it weakens the
  `read.io` reservation and lets a read-only device read tool input.
- **Require `read.io` for the whole route.** Rejected: a token without
  `read.io` could no longer list pending approvals at all, losing the ids and
  deadlines it needs to at least see that an approval waits.
- **Not expose the input and ship a card without it.** Rejected: the owner
  would approve blind, which the acceptance criterion forbids.
- **Put the input on the SSE event or the journal.** Rejected: it would widen
  every stream subscriber's view and persist personal data in the journal for
  no gain; the card already refetches over REST.

## Consequences

- `docs/spec/api.md` section 16.3 documents the field and its scope rule; the
  contracts package is unchanged and the SSE event stays as it was.
- A client always sees tool and deadline; it sees input only with `read.io`
  and otherwise shows `Input: not available`.
- A future consumer that needs input on the stream must file a new ADR; the
  journal and observation paths must not start carrying it.

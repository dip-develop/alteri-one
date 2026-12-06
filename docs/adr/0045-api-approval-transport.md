# 0045. The HTTP API is the interactive approval transport

- Status: Accepted
- Date: 2026-12-05

## Context

Section 8.8 of `docs/spec/domain.md` defines `ApprovalChannel` as the
interactive half of an approval, but the daemon never installed one.
`Daemon.start` passed `approvalChannel: null` to `registerProfile` unless a
caller injected a channel, and `registerProfile` derives
`hasInteractiveChannel` from exactly that argument. An `ask` rule therefore
denied immediately in the shipped daemon: `PolicyGate` was installed with
`hasInteractiveChannel: false` and reached `DenyAllApprovals`, even though the
HTTP API already served `GET /v1/approvals` and `POST /v1/approvals/{id}`.

The API path already existed and was tested: `ApprovalDecisionSink` is the
shared delivery point, the run bridge registers a future per ask, and the
resource completes it. What was missing was a channel that makes that path the
default, so the gate can keep an `ask` as `ask` and let the owner answer over
HTTP.

`StdinApprovalChannel` cannot be that default. It blocks a terminal read that
the timeout cannot cancel, and a daemon has no interactive standard input. It
stays for a foreground `chat` session.

## Decision

The HTTP API is the daemon's interactive approval transport.

- `ApprovalDecisionSink.register(id, runId: ...)` stores the completer and then
  publishes an `ApprovalRegistration(id, runId, decision)` on a synchronous
  broadcast `registrations` stream. The run id is part of the registration so
  a channel can match its prompt without inspecting the journal or the bloc.
- `ApiApprovalChannel` observes that stream, keeps
  `pending[runId] = registration.decision`, and returns the future when
  `askApproval` carries the same `RunId`. Matching is exact equality; run ids
  may contain `:` and a decision for run A must never answer run B. It never
  calls `register` itself, so an ask has exactly one completer and there is no
  deadlock between two of them.
- `abandon(id)` completes the pending future with `false` instead of dropping
  it. An ask that is abandoned because the inner channel answered first, the
  run was cancelled, or the run stopped can therefore never hang. A later
  `decide` remains `alreadyDecided`, and the HTTP route maps that to `409`.
- `ApprovalDecisionSink.close()` completes every pending ask with `false` and
  closes the registrations stream. `Daemon.stop` disposes the API channel and
  calls it, so shutdown cannot leave a run waiting on a decision.
- `Daemon.start(approvalChannel: null)` now means "use the API channel": the
  daemon builds `ApiApprovalChannel(getIt<ApprovalDecisionSink>())` and passes
  it to `registerProfile`. `registerProfile` and `PolicyGate` are unchanged;
  `hasInteractiveChannel` is still derived from "a channel was supplied". An
  explicit channel still overrides the default, which the e2e and channel
  tests rely on.
- There is no notify/push port in the MVP. A request with no connected client
  waits the full per-mode window (60 s for chat or resident, 24 h for task) and
  then refuses. This satisfies the no-silent-wait rule: the request is
  journalled before the prompt and published on the `approvals` topic, so it
  is visible to a client that connects later, and the wait always ends in a
  recorded `timeout`.

## Alternatives

- **Call `register` a second time from the channel on the same id.** Rejected:
  two completers for one ask means the sink and the channel can each wait on
  the other's future, and a decision completes only one of them. The channel
  observes the sink's registration instead.
- **Read `ApprovalsBloc` to find the pending request.** Rejected: the bloc is
  a projection and can lag the sink or be cleared independently; the sink is
  the authority on whether an approval is still pending.
- **Add a push/notify port so a client is told about an approval.** Rejected
  for the MVP: it is already post-MVP. The `approvals` topic on SSE carries the
  request today, and the rule above makes a late client safe.
- **Keep denying when no channel is injected.** Rejected: it makes the
  documented API path unreachable unless a caller knows to inject the channel,
  and it turns an `ask` rule into a silent deny in the shipped daemon.

## Consequences

- An `ask` rule now waits where it used to deny immediately when no channel
  was injected. A daemon with no connected client spends the per-mode window
  on the request before the `timeout` refusal; that is the intended no-silent-
  wait behaviour and is documented in `docs/spec/domain.md` section 8.8.
- A run blocked in `waitingApproval` is resumed by `POST /v1/approvals/{id}`;
  a second decision is `409`, and an unknown id is `404`.
- `ApprovalDecisionSink` grows a `registrations` stream, an `ApprovalRegistration`
  type, and `close()`; `abandon` changes from "drop the future" to "complete
  it `false`". Tests of the sink cover both.
- `Daemon.stop` closes the sink, so a pending ask ends as a refusal rather
  than outliving the daemon.
- `StdinApprovalChannel` is unchanged and remains an explicit channel for a
  foreground session.

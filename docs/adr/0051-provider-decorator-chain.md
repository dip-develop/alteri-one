# 0051. Provider decorator chain: timeout, retry, redaction

- Status: Accepted
- Date: 2026-12-07

## Context

`docs/spec/providers.md` section 12.2 listed `TimedLlm`, `RetryingLlm`, and
`RedactingLlm` as a design target: the provider applied its own call timeout,
performed no retry, and `retry.attempts` was parsed and validated but inert.
Issue #218 records the gap as batch B7b. The owner approved implementing the
chain on 2026-12-07, with two decisions: redact the exact configured secrets
plus any `Bearer <token>` fragment from thrown errors (not pattern-only
detection), and keep the provider's own timeout as the transport guard while
giving `TimedLlm` the same value.

## Decision

`AgentDepsFactory.forRun` wraps the raw provider in a fixed order:

```dart
RedactingLlm(
  RetryingLlm(
    JournalingLlm(
      TimedLlm(raw, timeout),
      journal,
      runId,
      redactionSecrets: secrets,
    ),
    attempts: retryAttempts,
  ),
  secrets: secrets,
)
```

- **The order is fixed.** `TimedLlm` is innermost, so every attempt is bounded.
  `JournalingLlm` wraps it, so a timed-out attempt writes `modelStarted`, then
  `failed`, before the retry starts the next attempt; a retry never replaces or
  hides the failed record of the attempt that timed out. `RetryingLlm` wraps
  journaling, so each attempt is journaled separately and the budget counts
  attempts, not journal records. `RedactingLlm` is outermost, so only the error
  that finally leaves the chain is redacted.
- **Retry policy.** `RetryingLlm` retries only a transient failure: a
  `TimeoutException`, an `LlmUnavailable` with no status, `408`, `429`, or a
  status of `500` or above. A permanent client error (`400`, `401`, `403`,
  `404`) and the provider's malformed-body `LlmUnavailable(200)` are rethrown
  at once. A malformed turn is a returned `Turn` with `ToolCall.isMalformed`
  set, not an error, so it is returned at once and never retried; any other
  thrown error is rethrown unchanged. `attempts: 0` makes exactly one call and
  `attempts: 2` makes at most three. A model call has no side effects, so
  repeating it is safe. There is no backoff: the next attempt starts
  immediately after the previous failure.
- **Redaction rule.** The exact configured secrets are supplied by the
  composition root and are not pattern-derived; the API key of the profile's
  validated `models` entry (`ModelConfig.apiKey`, after `${env:NAME}`
  substitution) is the only source. `RedactingLlm` replaces each configured
  secret and removes a bearer token by a fixed `Bearer` prefix match, writing
  `[redacted]`. The same redaction is applied inside `JournalingLlm`, so the
  journaled error description also carries no configured secret or bearer
  token. An `LlmUnavailable` keeps its status and gets a redacted message; a
  `StateError` gets a redacted message; any other error whose description
  changes is replaced with a `StateError` carrying the redacted description and
  the original stack trace. A message with neither a configured secret nor a
  bearer token is rethrown as the same object.
- **Double timeout.** The provider keeps its own `http.Client` timeout as the
  transport guard, because only the provider can abort the request. `TimedLlm`
  receives the same `timeout_seconds` and bounds the whole `complete` call, so a
  provider that ignores or hangs before its own guard cannot stall the run.
  Both guards use the same value; neither undercuts the other.
- **A timed-out attempt is abandoned, not cancelled.** `Future.timeout` (and
  `TimedLlm`) stops waiting; the provider-side request may still finish. Its
  reply is discarded and it is not charged to the run's `maxTokens` or the daily
  spend, because only a returned `Turn` carries `usage`.
- **Retries do not observe cancel or pause.** `RetryingLlm` has no
  `CancelToken` or `PauseSignal`; a cancel or pause arriving during a retry
  sequence is observed only when the chain returns to the agent loop.

`Daemon.start` receives the settings from the composition root and registers
them with `registerLlmTuning` before `AgentDepsFactory` resolves. The
composition root reads them from the profile's `models` entry
(`timeout_seconds`, `retry.attempts`, `api_key`). With no `models` block there
is no entry: `callTimeout` is `null` (no `TimedLlm`), `retryAttempts` is `0`
(one call), and `redactionSecrets` is empty, which is today's behaviour plus the
harmless bearer-token redaction.

## Alternatives

- **Retry inside journaling.** Rejected by the fixed order: it would write one
  record for a call that was retried internally and hide how many attempts
  failed, instead of one failed record per attempt.
- **Journal the raw provider error.** Rejected: the journal stores plaintext,
  and a thrown message may echo a configured secret even though the provider
  contract forbids it. `JournalingLlm` therefore redacts the configured secrets
  before it bounds and writes the description.
- **Pattern-derived secrets.** Rejected by the owner: a pattern matches too much
  or too little, so the exact configured secrets are supplied by the
  composition root. The `Bearer` prefix is the one fixed exception.
- **Remove the provider timeout and rely on `TimedLlm`.** Rejected: `Future.timeout`
  abandons the future but does not cancel the underlying HTTP request, so the
  provider's own timeout stays the transport guard.
- **Implement the retry loop in the provider.** Rejected: one policy in one
  place; the provider parses and validates `retry.attempts` but does not act on
  it, and the core decorator is shared by every provider.

## Consequences

- `retry.attempts` is effective: a profile entry with `attempts: 2` makes at
  most three calls before the same `LlmUnavailable` reaches the agent loop.
- A timed-out attempt is visible in the journal as a failed model call, one per
  attempt, so an operator can see the retry budget being spent. Its journaled
  error text is redacted in the same decorator.
- The decorators are core classes (`runtime/core/lib/src/application/agent/llm_decorators.dart`);
  no provider public API changes and no core object crosses the provider
  boundary.
- The provider's response bodies still never reach an error or a log; the
  redacting decorator is a second line for a thrown message that nevertheless
  echoes a configured secret.
- This supersedes the ADR-0012 consequence that no model-call timeout exists
  and that a hung provider blocks the step: `TimedLlm` now bounds each attempt.
  ADR-0012 itself is unchanged; `JournalingLlm`'s class documentation points
  here.
- The chain runs only for the production per-run path. Constructing `AgentDeps`
  directly or resolving `LlmPort` from the container still bypasses it, and
  enforcing that remains out of scope, as ADR-0012 notes for journaling.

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
    JournalingLlm(TimedLlm(raw, timeout), journal, runId),
    attempts: retryAttempts,
  ),
  secrets: redactionSecrets,
)
```

- **The order is fixed.** `TimedLlm` is innermost, so every attempt is bounded.
  `JournalingLlm` wraps it, so a timed-out attempt writes `modelStarted`, then
  `failed`, before the retry starts the next attempt; a retry never replaces or
  hides the failed record of the attempt that timed out. `RetryingLlm` wraps
  journaling, so each attempt is journaled separately and the budget counts
  attempts, not journal records. `RedactingLlm` is outermost, so only the error
  that finally leaves the chain is redacted.
- **Retry policy.** `RetryingLlm` retries only an unavailable provider
  (`LlmUnavailable`, including the `null`-status form `TimedLlm` produces) and a
  `TimeoutException`. A malformed turn is a returned `Turn` with
  `ToolCall.isMalformed` set, not an error, so it is returned at once and never
  retried; any other thrown error is rethrown unchanged. `attempts: 0` makes
  exactly one call and `attempts: 2` makes at most three. A model call has no
  side effects, so repeating it is safe.
- **Redaction rule.** `RedactingLlm` replaces every configured secret and any
  `Bearer <token>` fragment in a thrown message with `[redacted]`. An
  `LlmUnavailable` keeps its status and gets a redacted message; a `StateError`
  gets a redacted message; any other error whose description changes is
  replaced with a `StateError` carrying the redacted description. A message with
  neither a configured secret nor a bearer token is rethrown as the same object.
  The secrets come from the composition root: the API key of the profile's
  validated `models` entry (`ModelConfig.apiKey`, after `${env:NAME}`
  substitution). The decorator never detects secrets by pattern.
- **Double timeout.** The provider keeps its own `http.Client` timeout as the
  transport guard, because only the provider can abort the request. `TimedLlm`
  receives the same `timeout_seconds` and bounds the whole `complete` call, so a
  provider that ignores or hangs before its own guard cannot stall the run.
  Both guards use the same value; neither undercuts the other.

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
- **Redaction inside the journaling decorator.** Rejected: redaction is a
  boundary control for errors that leave the model chain, and the journal is
  written by an existing decorator whose bounded error description is already
  required to be secret-free by the provider contract (section 12.3). Keeping
  redaction outermost leaves the journal behaviour unchanged.
- **Pattern-only secret detection.** Rejected by the owner: a pattern matches
  too much or too little, so the exact configured secrets are supplied by the
  composition root.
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
  attempt, so an operator can see the retry budget being spent.
- The decorators are core classes (`runtime/core/lib/src/application/agent/llm_decorators.dart`);
  no provider public API changes and no core object crosses the provider
  boundary.
- The provider's response bodies still never reach an error or a log; the
  redacting decorator is a second line for a thrown message that nevertheless
  echoes a configured secret.
- The chain runs only for the production per-run path. Constructing `AgentDeps`
  directly or resolving `LlmPort` from the container still bypasses it, and
  enforcing that remains out of scope, as ADR-0012 notes for journaling.

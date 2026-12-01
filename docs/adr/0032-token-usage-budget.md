# 0032. Token-usage budget enforcement

- Status: Accepted
- Date: 2026-11-30

## Context

`docs/spec/domain.md` section 8.3 gives `Budget` four limits — `maxSteps`, `maxTokens`, `maxDuration`, `maxOutputTokens` — but the section 9 loop enforced only `maxSteps`. `Turn` carried no usage, so the loop could not enforce `maxTokens`, and there was no daemon-wide daily spending limit. Q11 in `docs/spec/open-questions.md` recorded the gap and the conservative choice (enforce `maxSteps` only, revisit when the provider reports usage). M6 `task` mode needs the cumulative token budget and the global daily limit (section 29.5) to keep a long run from spending without bound.

## Decision

`Turn` gains an additive, optional `usage` (`TokenUsage` with input and output tokens) in `packages/provider_api`. It is optional so a provider that reports no usage leaves `Turn.usage` `null` and existing callers are unaffected. The `llama_cpp` provider parses the usage its server returns.

The agent loop accumulates the tokens each turn consumes and enforces `maxTokens` at the top of the next step; the per-reply `maxOutputTokens` cap stays the per-call limit, and `maxSteps`/`maxDuration` are checked before each step. A daemon-wide `DailySpendLedger` is charged the same tokens and enforces the configured daily limit; the counter resets when the UTC day changes. Exhausting any of these moves the run to `budgetExceeded` (section 8.1). A provider that reports no usage leaves the token and daily budgets untouched, but the step and wall-clock caps still apply.

## Alternatives

- **Keep enforcing only `maxSteps` (the Q11 conservative choice).** Rejected: a `task` run could spend unbounded tokens; the usage seam now exists, so the budget is enforceable.
- **Make `usage` required on `Turn`.** Rejected: it would be a breaking change to the provider contract and would break providers that cannot report usage; additive and optional keeps the wire and the API stable.
- **Enforce the token budget per run only, with no daily limit.** Rejected: section 29.5 requires a global daily spending limit on top of the per-run budget, so a single daemon-wide ledger is needed.
- **Charge the daily ledger only at run end.** Rejected: a crash or a long run would let spending cross the limit before it is charged; charging per turn keeps the limit tight.

## Consequences

- `packages/provider_api` (minor bump) gains `TokenUsage` and `Turn.usage`; `providers/llama_cpp` parses it; `runtime/core` accumulates tokens and enforces `maxTokens` and the daily limit.
- The daemon config gains a `daily` block (`alterione.yaml`) read into the `DailySpendLedger`; a `null` limit means unlimited, the fail-closed default before the daemon installs the configured limit.
- Q11 is resolved: `maxSteps`, `maxDuration`, and `maxOutputTokens` are enforced by the loop, and `maxTokens` plus the daily limit are enforced once `Turn.usage` is reported.
- A provider that reports no usage leaves the token and daily budgets unenforced; the step and wall-clock caps remain the guard for such providers.

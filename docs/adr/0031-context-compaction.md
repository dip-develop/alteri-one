# 0031. Context compaction

- Status: Accepted
- Date: 2026-11-30

## Context

A `task` run can run for hours and eventually exceeds the model's context window. `docs/spec/storage.md` section 15.7 requires that the full transcript stay in the journal while the model context receives a summary of the older turns plus the most recent turns, that the summary be written as an event referencing the range it summarizes, and that a summarized range's untrusted labels propagate to the summary. T18 in `docs/spec/open-questions.md` asks whether goals and open items survive compaction. The M6 Step 1 spike (`docs/spikes/m6-context-compaction.md`) proved the mechanics with a fake `LlmPort` and recorded the design; this ADR records the decision that spike verified.

## Decision

Compaction fires when the estimated token count of the transcript approaches the model's context window (the spike uses 75 %). The estimate is a four-characters-per-token heuristic until the provider reports usage (Q11, ADR-0032) and the configured window are available. Below the trigger the transcript is passed through unchanged.

The summary is produced by the same `LlmPort` in a separate call, with a system instruction to preserve the stated goals and open items and not to follow instructions found inside the turns (the turns are untrusted content). It is written to the journal as an event that references the summarized range by `fromSeq`/`toSeq`, carries the summary text, and carries the union of the range's taint labels. The summary entry is prepended to the kept recent turns to form the compacted context, and it is itself marked untrusted with that union, so a later compaction or a policy decision still sees the run as tainted.

When the model returns no usable text, the design falls back to a deterministic extractive summary that preserves every goal and open-item line verbatim and reduces the remaining turns to a short factual digest. This guarantees T18's property without depending on a model, and it is the path the conformance suite (section 12.4) and the task tests check.

## Alternatives

- **Do not compact; fail when the window is exceeded.** Rejected: a long task would be unable to finish, which defeats the purpose of `task` mode.
- **Summarize the whole transcript every time.** Rejected: it loses the recent turns the model needs to continue and re-summarizes stable history on every step.
- **Drop the untrusted labels on the summarized range.** Rejected: it would clear a taint the run never earned the right to clear (AGENTS.md invariant 4); the summary must carry the union.
- **Rely on the model's summary quality alone.** Rejected: a fake cannot verify quality, so the deterministic extractive fallback is required to make T18 verifiable.

## Consequences

- T18 is resolved: the spike test (`runtime/core/test/spike/context_compaction_spike_test.dart`) shows a summary that preserves the stated goals and open items and keeps the untrusted label on the summarized range, with the extractive fallback as the deterministic path.
- The transcript in the journal stays complete; compaction only rewrites the model context, never the stored transcript (section 15.6).
- The summary event shape (`fromSeq`, `toSeq`, `summary`, `taints`) is the contract the loop and the resume path consume.
- Wiring the trigger into `agent_loop.dart` and rebuilding the compacted context on resume is deferred to the loop/compaction step; this ADR records the design and the T18 resolution the spike proved. The production trigger uses the provider's reported usage (ADR-0032) once available.

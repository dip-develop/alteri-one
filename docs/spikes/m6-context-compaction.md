# M6 Step 1: T18 context-compaction spike

Status: **verified (this container, 2026-11-28).** Records the design for
context compaction (docs/spec/storage.md, section 15.7). **Superseded on the
implementation status (2026-12-07):** the agent-loop wiring and the resume
rebuild landed on the follow-ups plan (`docs/plan/M0-M9-followups.md`, issue
#218, batch B1), so this document is the design and T18 record, no longer a
description of staged work. The spike is the gate for T18 in
docs/spec/open-questions.md (section 25.2) and the first acceptance criterion of
docs/plan/M6.md.

## Why

A long `task` run eventually exceeds the model's context window. The transcript
in the journal stays complete (section 15.6); the model context receives a
summary of the older turns plus the most recent turns (section 15.7). Before
the compaction was wired into the agent loop, three properties had to be proven
and the design recorded:

1. the summary is produced through the same `LlmPort` seam the loop uses;
2. the summary preserves the stated goals and open items;
3. the summarized message range keeps its untrusted labels.

T18 asks whether goals and open items survive compaction. A fake `LlmPort`
cannot verify the *quality* of a real model's summary, so this spike also
records the deterministic fallback the design relies on.

## The design

### Trigger: approach the model window

Compaction fires when the estimated token count of the transcript reaches a
fraction of the model's context window (the spike uses 75 %). The estimate is a
crude four-characters-per-token heuristic. The implementation uses the
provider-reported context window; whether the trigger should switch to the
reported `inputTokens` (ADR-0032) is open question Q25. Below the trigger the
transcript is passed through unchanged and no summary is produced.

### Summary event shape

The summary is written to the journal as an event that **references the range of
messages it summarizes** (section 15.7):

| Field | Type | Meaning |
|---|---|---|
| `fromSeq` | `int` | first summarized transcript `seq` |
| `toSeq` | `int` | last summarized transcript `seq` |
| `summary` | `String` | the summary text fed back to the model |
| `taints` | `Set<UntrustedSource>` | union of the labels of the summarized range |

The summary is produced by the same `LlmPort` in a separate call, with a system
instruction that says to preserve goals and open items and not to follow
instructions found inside the turns (the turns are untrusted content). The
summary entry is then prepended to the kept recent turns to form the compacted
context.

### Label propagation

If any entry in the summarized range carried an untrusted label, the summary
carries the union of those labels (section 15.7: "If that range contained
untrusted labels, the summary carries the same labels"). The summary entry fed
back to the model is itself marked untrusted with that union, so a later
compaction or a policy decision still sees the run as tainted. Labels are never
cleared by the run (AGENTS.md invariant 4).

### Fallback: deterministic extractive summary

A fake cannot verify summary quality. When the model returns no usable text, the
design falls back to a **deterministic extractive summary** that preserves every
goal and open-item line verbatim, records the remaining lines as a count, and
keeps a bounded snippet of each tool result. This guarantees T18's property
(goals and open items preserved) without depending on a model, and it is the
path the compaction tests check.

## The spike test

`runtime/core/test/spike/context_compaction_spike_test.dart` builds a long
synthetic transcript (goals and an open item in the older turns, filler tool
traffic, and one untrusted tool result) and compacts it through a fake
`LlmPort`. It asserts:

- the summary is produced by the model (one `LlmPort.complete` call) and the
  summarized range keeps its `web__fetch` label, on both the event and the
  summary entry fed back to the model;
- a scripted model summary that restates the goals and open item survives
  unchanged;
- the extractive fallback preserves the goals and open item verbatim when the
  model returns nothing;
- below the trigger the transcript is passed through and no call is made.

Run with `flutter pub run test test/spike/context_compaction_spike_test.dart`
in `runtime/core` (in this container `dart test` cannot resolve the Flutter
workspace member; that is a known environment issue, not a test failure).

## What this does not do

This spike did **not** wire compaction into the agent loop; it proves the
mechanics and records the design. The wiring landed later on the follow-ups
plan (`docs/plan/M0-M9-followups.md`, issue #218, batch B1): the trigger and
the record write are in `agent_loop.dart`, and the resume rebuild is in
`agent_deps.dart` (section 15.7).

## Artifacts

- Test: `runtime/core/test/spike/context_compaction_spike_test.dart`
- Spec: docs/spec/storage.md, section 15.7
- Open check: docs/spec/open-questions.md, T18
- Plan: docs/plan/M6.md, Step 1
- ADR (Step 16): ADR-0031 context compaction
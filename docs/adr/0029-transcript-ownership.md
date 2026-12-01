# 0029. Transcript ownership and write protocol

- Status: Accepted
- Date: 2026-11-28

## Context

`docs/spec/storage.md` section 15.6 defines a `transcripts` box that stores the model messages, assistant turns, and tool results of a run, an `artifacts` directory addressed by hash, and a `checkpoints` box. `docs/adr/0012-model-call-journaling.md` assigned transcript persistence to the `JournalingLlm` decorator and deferred it. That assignment does not fit: the agent loop owns the mutable message list (it appends the assistant turn and the tool results), while `JournalingLlm` sees only the messages of one model call and never the tool results. The journal deliberately stores no prompt or reply text (section 15.1), so the transcript cannot live in the `steps` box either. The gap was tracked as Q15 in `docs/spec/open-questions.md`.

The transcript also has to carry the run's taint labels per entry, so a later compaction can propagate them (section 15.7), and it has to record large tool results as artifacts with a reference rather than inline (section 15.6). Neither the provider decorator nor the journal port is in a position to do that.

## Decision

A new application-layer component, `TranscriptRecorder`, owns the transcript. It is not the `JournalingLlm` decorator and it is not the journal port. The recorder holds a `TranscriptPort` and the `RunId`, and the agent loop calls it at two points: after it appends an assistant turn, and after it appends a tool-results batch. Each call writes one `TranscriptEntry` (the message, the taint labels active at that point, and the time) and the store assigns the entry's `seq` from the per-run key `{runId}:{seq:012}`.

The `TranscriptPort` is the seam. `HiveTranscriptStore` implements it over three stores (section 15.6): a `transcripts` `LazyBox<String>` keyed `{runId}:{seq:012}`, a `checkpoints` `Box<String>` keyed `cp:{runId}:{cpId}`, and an `artifacts` directory addressed by `{sha256}`. Artifacts are immutable and deduplicated by hash. The artifact quota is read from configuration (default 2 GB); a write that would exceed it fails and old data is never deleted silently. A file larger than the threshold (default 10 MB) is not copied: the checkpoint records only its hash and the marker `not restorable`.

`JournalPort` is extended with transcript and checkpoint append and read methods so the daemon, which already holds the journal, can read a run's transcript and checkpoints for the API. `HiveJournal` implements them by delegating to the same `HiveTranscriptStore` it opens, so there is one store and one artifacts directory.

The write protocol is: the loop appends the message to its in-memory list, then awaits the recorder, which writes and flushes the entry. The transcript is a projection for resume and compaction, not a gate, so a recorder failure is swallowed by the loop and never changes the run outcome; the in-memory list stays authoritative for the current run.

Q15 is resolved by this ADR.

## Alternatives

- **Keep transcript persistence in `JournalingLlm` (ADR-0012).** Rejected: the decorator never sees the tool results, which are half the transcript, and it would have to be handed the mutable message list, coupling it to the loop's state.
- **Store the transcript in the `steps` box.** Rejected: the journal deliberately stores no prompt or reply text (section 15.1), and mixing full messages into the append-only step log would bloat it and leak text into a box the recovery path scans.
- **Make the journal port the transcript owner.** Rejected: it would give the port a second, large, text-heavy responsibility and force every `JournalPort` fake to store messages. The port gains only thin append and read delegates; the store and the recorder own the behaviour.
- **Write the transcript after the whole run.** Rejected: a crash would lose the transcript, and resume (section 29.3) needs the entries that were already produced.

## Consequences

- `TranscriptPort` and `HiveTranscriptStore` are new; the store owns the `transcripts` and `checkpoints` boxes and the `artifacts` directory.
- `JournalPort` grows transcript and checkpoint append and read methods; `HiveJournal` delegates them to the store, so the daemon reads transcripts through the journal it already holds.
- `AgentDeps` carries an optional `TranscriptRecorder`; the loop calls it after an assistant turn and after a tool batch. A run without a recorder (a chat run, or a test) behaves exactly as before.
- The recorder failure is swallowed: the transcript is a projection, and a lost entry must not fail a run whose outcome is already decided.
- Artifacts are content-addressed and immutable; garbage collection and the per-run reference tracking are deferred to the checkpoint work (plan Step 13).
- The 64 KB inline threshold for tool results and the compaction wiring are deferred to Step 13; this step lands the store, the recorder, and the quota and oversize rules.
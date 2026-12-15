# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.3.0

- Add `input` to `ApprovalRequestView`: the decoded JSON tool arguments
  `GET /v1/approvals` reports (`null` when the caller's token lacks `read.io`
  or the field is absent), so a client can show what the owner is being asked
  to approve. (M10 Batch 4, #234.)

## 0.2.0

- Add `mode` to `createRun()` for `POST /v1/runs`: the mode (`chat`, `task`, or
  `resident`) is sent only when non-null and an unknown value is rejected
  locally with an `ArgumentError`. (M10 Batch 3, #234.)
- Add `getTranscript(runId)` for `GET /v1/runs/{id}/transcript` (scope
  `read.io`) with the `TranscriptView`, `TranscriptEntryView`, `ToolCallView`,
  and `ToolResultView` wire models, so a client can render the conversation and
  the tool calls and results. (M10 Batch 3, #234.)
- Add `listTriggers()`, `setTriggerEnabled(id, enabled)`, and the `TriggerView`
  wire model for the M9 trigger resources (`GET /v1/triggers` and
  `PATCH /v1/triggers/{id}`), so a client can list the loaded triggers with
  their enabled/last-fired/next-fire state and enable or disable one. (M9
  Step 6, #158.)
- Add `getCheckpoints()` and `restoreCheckpoint()` for the M6 task-mode run
  resources (`GET /v1/runs/{id}/checkpoints` and
  `POST /v1/runs/{id}/checkpoints/{cid}:restore`), with the `CheckpointView`
  and `CheckpointFileView` wire models; add `changed_files` to `RunView`.
  (M6 Step 14, #109.)
- Add `getDoctorReport()` for the read-only `GET /v1/doctor` route, with the
  `DoctorReportView`/`DoctorCheckView` wire models, so `alterione doctor` can
  render the core-known health facts (configuration, scopes, extensions,
  providers, `llama-server` tools, `distribution.yaml`). (M4 Step 14, #70.)
- Add the HTTP + SSE client over `package:http`: REST methods for the `/v1`
  info, health, runs (create/list/get and `:cancel`/`:pause`/`:resume`),
  approvals, and extensions routes; a reconnecting `GET /v1/events` SSE reader
  that resumes from `since`/`Last-Event-ID` and surfaces unknown events as
  `UnknownEvent`; a bearer-token holder; and injectable `http.Client` for tests.
  Depends only on `contracts` and `http`. (M4 Step 8, #70.)

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

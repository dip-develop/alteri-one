# M7 Step 1: T17 `dart language-server` transport spike

Status: **verified (this container, 2026-12-01).** Records the LSP transport
facts and the process/stdio host-call design before M7 Step 2 (host process
capability) and Steps 3–4 (JSON-RPC client and lifecycle) are built. The spike
is the gate for T17 in `docs/spec/open-questions.md` (section 25.2) and the
first acceptance criterion of `docs/plan/M7.md`. It revisits
[ADR-0004](../adr/0004-lsp-client.md). The M7 e2e was re-run against a real
`dart language-server` on the owner's Linux host on 2026-12-22 (issue #217);
see the dated section at the end of this file.

## Why

`task` mode needs precise navigation and diagnostics from a language server
(`docs/spec/integrations-lsp-mcp.md`, section 28.2). Before the client is built
on an in-house JSON-RPC stack (ADR-0004), three protocol facts must be proven
against a real server rather than assumed from the specification:

1. the framing on the wire (`Content-Length`-prefixed JSON-RPC 2.0);
2. the negotiated **position encoding** — UTF-8 is preferred, UTF-16 is the LSP
   default (section 28.2, step 2) [VERIFY T17];
3. the **diagnostics source** — pull (`textDocument/diagnostic`) when the server
   advertises `diagnosticProvider`, otherwise pushed
   `textDocument/publishDiagnostics` (section 28.2, step 4).

T17 also asks whether the transport the extension needs (start process, write
stdin, read stdout, kill) fits the existing request/response frame channel, or
needs a new op or a streaming frame. That is a cross-module decision (contracts +
sdk + core + daemon) and is routed to the `architect` subagent for sign-off
before Step 2 (plan Step 1 flag).

## The spike test

`extensions/lsp/test/spike/lsp_spike_test.dart` spawns a real
`dart language-server` on a temporary one-file Dart project with a deliberate
error (`var x = ;`), then:

1. sends `initialize` with `Content-Length` framing, advertising
   `general.positionEncodings: [utf-8, utf-16]` and the pull-diagnostics
   capability, and reads the response;
2. derives the negotiated encoding from the server's
   `capabilities.positionEncoding` (UTF-8 when advertised, else UTF-16) and
   asserts the server's answer is consistent with what it advertised;
3. sends `initialized` and `textDocument/didOpen`, then reads diagnostics —
   issuing `textDocument/diagnostic` when `diagnosticProvider` is advertised,
   otherwise waiting for a pushed `textDocument/publishDiagnostics`;
4. asserts at least one diagnostic arrives and records the source.

The test uses `dart:io` because it is a test harness; the production extension
must not (`extensions/AGENTS.md`, section 28.2). It calls `markTestSkipped` when
the `dart` binary cannot be resolved, so CI without the SDK still passes.

Run with `flutter pub run test test/spike/lsp_spike_test.dart` in
`extensions/lsp` (in this container `dart test` hits the workspace Flutter
wall; that is a known environment issue, not a test failure).

## Findings (this container, 2026-12-01)

Environment: Dart SDK 3.14.1 (stable), linux_x64. Server:
`Dart SDK LSP Analysis Server` version `3.14.1`.

| Fact | Result |
|---|---|
| Framing | `Content-Length: <n>\r\n\r\n<body>`, JSON-RPC 2.0. The server also sends a `Content-Type: application/vscode-jsonrpc; charset=utf-8` header the client must tolerate and ignore. |
| `positionEncoding` advertised | **absent** — the server does not echo `capabilities.positionEncoding` even when the client offers `utf-8`. |
| Negotiated position encoding | **UTF-16** (the LSP default). UTF-8 is *not* available on this server build. |
| Pull diagnostics (`diagnosticProvider`) | **not advertised** — `capabilities.diagnosticProvider` is absent. |
| Diagnostics source | **pushed** `textDocument/publishDiagnostics` (two diagnostics for the error file: `missing_identifier` and `unused_local_variable`). |
| Other notifications | The server emits `$/analyzerStatus` (`isAnalyzing` true/false) around analysis; the client must ignore unknown notifications. |
| `textDocumentSync` | `change: 2` (incremental); `openClose: true`. The client may send full-text `didChange` regardless. |

Conclusion: on the MVP server (`dart language-server` 3.14.1) the client negotiates
**UTF-16** and consumes **pushed** `publishDiagnostics`. The design keeps the
pull path (`textDocument/diagnostic`) behind the `diagnosticProvider` capability
check so a future server that advertises it is used automatically; the fallback
is push, exactly as section 28.2 and the T17 mitigation ("fall back to
`publishDiagnostics` and UTF-16") prescribe. T17 is resolved for the MVP server;
other language servers are configuration examples, not verified here
(plan "Open checks").

## Process/stdio host-call design (for architect sign-off)

The extension runs in-process (built-in or loaded) and has **no `dart:io`**
(section 28.2, `extensions/AGENTS.md`). It cannot start or pump a child process
itself. The host must expose a `process:<id>` capability (section 28.1,
`docs/plan/M7.md` Step 2) with four operations the extension drives over the
existing host-call frame channel:

| Operation | Input | Output |
|---|---|---|
| `process.start` | `id`, `command`, `args`, `env_allow` (values from `${env:...}`) | a JSON-native `process_id` handle |
| `process.write_stdin` | `process_id`, `bytes` (base64) | `ok` |
| `process.read_stdout` | `process_id`, `max_bytes` | `bytes` (base64), `eof` flag |
| `process.kill` | `process_id` | `ok` |

The `process:<id>` permission is checked per call by `PolicyGate`; a call
without it is denied and journalled (section 28.1, invariant 3). The process
environment is limited to `env_allow`. `HostProcess` is `Process.start`-backed
in `runtime/core/infrastructure/daemon/`.

### How streaming fits the frame channel — new ops vs a streaming frame

The request/response frame channel correlates one reply per request id. LSP is
**not** request/response only: the server pushes `publishDiagnostics`,
`$/analyzerStatus`, and `$/progress` unsolicited, and `read_stdout` must return
whatever bytes are available so far without blocking the reply. Two shapes were
weighed:

- **A — new ops only (chosen).** `process.read_stdout` returns the bytes
  currently buffered plus an `eof` flag; the extension calls it in a loop. Push
  notifications are just bytes the extension's JSON-RPC layer parses and routes
  (`publishDiagnostics` cached, `$/progress` to the journal sink, per section
  28.2 steps 4 and 7). No new frame variant is needed: the frame channel stays
  pure request/response, and streaming is an ordinary read loop over
  `process.read_stdout`. This keeps `packages/contracts` additive and small.
- **B — a streaming frame.** Add a frame that carries a long-lived byte stream
  handle. Rejected for the MVP: it changes the frame protocol (a breaking shape
  for `packages/contracts` and both host clients), and the read-loop in A already
  delivers the bytes the JSON-RPC layer needs.

Recommendation: **shape A** — four additive ops (`process.start`,
`process.write_stdin`, `process.read_stdout`, `process.kill`), no new frame
variant. `read_stdout` is non-blocking and returns `eof`; the extension's
in-house JSON-RPC client (Step 3) owns framing, correlation, and notification
routing on top of the byte stream. This is the shape ADR-0033 (Step 10) should
record and the architect is asked to sign off before Step 2.

## Revisiting ADR-0004 (in-house client, ~400–600 lines)

ADR-0004 ("LSP client: in-house, minimal", accepted, "revisit after spike M7")
stands. The spike confirms its premises: the wire protocol is small
(`Content-Length` + JSON-RPC 2.0, no batching), the required surface is a fixed
set of methods plus three push notifications, and the whole client is testable
against a fake server. The transport facts (UTF-16, push diagnostics, tolerate
`Content-Type` and unknown notifications) are bounded and do not change the
estimate. Step 10 filed ADR-0033 (process host-call capability) and ADR-0034
(extension configuration delivery); neither supersedes ADR-0004. The in-house
LSP client is not a separate filed ADR — this spike is its record — and ADR-0004
is revisited by the T17 outcome, not superseded.

## What this does not do

This is a spike and design record only. It does **not** implement the host
process capability (Step 2, needs architect sign-off and owner approval for the
public `packages/` API change), the JSON-RPC client (Step 3), or the lifecycle
(Step 4). It does not touch `PolicyGate`, taint labels, or any `.g.dart` file.

## Artifacts

- Test: `extensions/lsp/test/spike/lsp_spike_test.dart`
- Spec: `docs/spec/integrations-lsp-mcp.md`, section 28.2
- Open check: `docs/spec/open-questions.md`, T17
- Plan: `docs/plan/M7.md`, Step 1
- ADRs (Step 10): ADR-0033 (process host-call capability), ADR-0034 (extension
  configuration delivery); the in-house LSP client is not a separate filed ADR
  (ADR-0004 stands, revisited by this spike)
## Release-gate re-run against a real `dart language-server` (2026-12-22, issue #217)

Issue #217 asks for the LSP e2e (`e2e/test/alteri_one_m7_e2e_test.dart`) to be
run against a real `dart language-server` on release hardware, not only the CI
fake. This host has a usable Dart SDK, so the gate was run for real and torn
down afterwards; nothing on the host was left behind.

**Environment:** Dart SDK 3.14.2 (stable) (Tue Dec 1 00:07:37 2026 -0800) on
`linux_x64`, resolved via fvm at `~/fvm/versions/stable/bin/dart`; Flutter
3.50.2 (stable, same fvm install); `Linux DM-PC 7.3.10-1-cachyos #1 SMP
PREEMPT_DYNAMIC Sun, 20 Dec 2026 19:07:54 +0000 x86_64 GNU/Linux`. The test's
`_resolveDartOrNull` resolved `Platform.resolvedExecutable` (the fvm Dart), so
the soft-skip did not trigger and the real-server test ran.

### Command

```sh
flutter pub get            # repository root (workspace resolution)
cd e2e && flutter pub run test test/alteri_one_m7_e2e_test.dart -r expanded
```

(`flutter pub run test`, not `dart test`: the workspace Flutter wall noted at
the top of this file still applies.)

### Result

Verbatim output, exit code 0:

```
00:00 +0: loading test/alteri_one_m7_e2e_test.dart
00:00 +0: M7 Step 9 LSP e2e a task run hovers, plans a rename, applies it, and reads diagnostics
warning: prompt file "/tmp/alterione_m7_e2e_HVXBER/.config/alterione/prompts/assistant.prompt" for profile "assistant" does not exist; using the built-in context instead
00:00 +1: M7 Step 9 LSP e2e the fake host rejects an edit outside the workspace root
00:00 +2: M7 Step 9 LSP e2e a denied write does not change the file
warning: prompt file "/tmp/alterione_m7_e2e_LXSDLG/.config/alterione/prompts/assistant.prompt" for profile "assistant" does not exist; using the built-in context instead
00:00 +3: All tests passed!
```

| Fact | Result |
|---|---|
| Real-server test (`a task run hovers, plans a rename, applies it, and reads diagnostics`) | **pass** against the real `dart language-server` spawned from the fvm Dart SDK 3.14.2 |
| Fake-host gate test (`the fake host rejects an edit outside the workspace root`) | pass |
| PolicyGate DENY test (`a denied write does not change the file`) | pass |
| Total | 3/3 passed, exit code 0 |
| Soft-skip triggered? | no — a real `dart` was on the resolved executable path |

The prompt-file warnings are expected: the temporary profile has no
`prompts/assistant.prompt`, so the built-in context is used.

### What this does not do

It does not run any other language server, and it does not replace the M3
real-`llama-server` conformance gate (still open on issue #217). The e2e runs
under the JIT VM by design (file header: AOT/loaded parity is the M5 e2e's
concern).

### Artifacts

- Test: `e2e/test/alteri_one_m7_e2e_test.dart`
- Issue: #217 ("Run the LSP e2e against a real `dart language-server`")

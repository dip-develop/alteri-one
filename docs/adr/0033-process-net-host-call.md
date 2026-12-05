# 0033. Process and network host-call capability, `processSpawn` journaling, and the `close()` lifecycle

- Status: Accepted; refines 0002 (the mcp_dart choice stands)
- Date: 2026-12-01

## Context

ADR-0030 gave an extension a host-call channel (`HostClient`/`HostApi`,
`host.request`/`host.result`/`host.error` frames) with file-system, one-shot
`shell` (argv, no pipes), `secret`, `netGet` (GET only), and memory operations.
Two MVP integrations need more than that surface offers:

- **LSP** (M7, section 28.2) speaks JSON-RPC 2.0 over a child process's
  stdin/stdout. It needs a long-lived process with stdin write, stdout/stderr
  read, and kill — not a one-shot `shell` that returns only after exit.
- **MCP** (M8, section 28.3) needs the same process capability for a stdio
  server, plus Streamable HTTP (POST with a body and a streamed response), not
  only `netGet`.

Both also need a **minimal child environment**: an external server must receive
only an allowlist of variables (`env_allow`), with values resolved from
`${env:...}` so the secret never enters the extension. The owner approved the
public `packages/contracts` + `packages/sdk` API and the host API change, the
`processSpawn` journaling, and the `close()` lifecycle (M7 Step 2 ≡ M8 Step 3,
unified).

## Decision

### Wire shape: new ops, no new frame kind

The process and HTTP operations are **new `op` values on the existing
`HostRequestFrame`/`HostResultFrame`/`HostErrorFrame`** (ADR-0030); no new frame
kind is added. The op vocabulary grows:

- `process.start` (args `argv`, `id`, `env_allow`, `cwd`) → result `{id}`;
- `process.write_stdin` (args `id`, `data_b64`);
- `process.read_stdout` / `process.read_stderr` (args `id`, `maxBytes`) →
  result `{data_b64, eof}`;
- `process.kill` (args `id`);
- `net.request` (args `method`, `url`, `headers`, `data_b64`, `stream`, `id`) →
  result `{id, status, headers}`;
- `net.read_body` (args `id`, `maxBytes`) → result `{data_b64, eof}`;
- `net.close` (args `id`).

`netGet` is kept for compatibility. Binary payloads travel as base64
(`data_b64`) on the wire; `packages/sdk` owns the encode/decode, so an
extension sees `List<int>` and never a base64 string.

### SDK surface and result types

`packages/sdk` adds to `HostClient`:
`processStart`/`processWriteStdin`/`processReadStdout`/`processReadStderr`/
`processKill` and `netRequest`/`netReadBody`/`netClose`, with the JSON-native
result types `ProcessHandle`, `ProcessRead`, `NetHandle`, `NetResponse`, and
`NetRead` **defined in the SDK, not in core** (an extension never receives a
core object). `netRequest` returns a record
`({NetHandle handle, NetResponse response})` so the caller can read or close the
body. Both the loaded `_FrameHostClient` (correlating by the existing `h{n}`
id) and the built-in `HostApiClient`/`_ScopedHostClient`/`_DenyHostClient`
implement the methods, mapping a core exception to `HostCallException` as today,
so the same extension source runs built-in and loaded.

### Core domain and application

`HostEffectOp` gains `processSpawn` (risk `destructive`, `needsCheckpoint ==
false`, like `shell`). `HostCallPort` gains `void close()`, and the domain
gains the `HostProcess`/`HostHttpClient` seams (`HostProcessHandle`,
`HostProcessRead`, `HostHttpHandle`, `HostHttpResponse`, `HostHttpRead`).

`HostApi` adds `process` and `http` fields (default fail-closed, like `shell`)
and dispatch cases for the new ops. Permission checks are **exact**:

- `process.*` → `process:<id>` (the id the process was started under, tracked
  per handle so a later read/write/kill re-checks the same grant);
- `net.*` → `net:<uri.host>`, no wildcard (a subdomain is a different host).

`env_allow` is resolved by the **host**, not the extension: each name is read
from the `SecretStore` gated by `host.secret:<NAME>`, and a missing secret fails
the start (fail-closed). The child environment is exactly the resolved map
(`includeParentEnvironment: false`), so no parent variable leaks and no secret
value ever appears in an error message.

`process.start` **journals `HostEffectOp.processSpawn`** (`path =
argv.join(' ')`, risk `destructive`) **before** `Process.start`; a journaling
failure aborts the spawn (invariant 5, fail-closed). `process.kill` does **not**
journal.

### Section 28.3 network gate

`netRequest` rejects a request whose scheme is not `https` and whose host is not
loopback with `InvalidRequestException` **before** the effect. Loopback is pure
string logic — `localhost`, any `*.localhost`, `::1`, and `127.0.0.0/8` — so the
check never resolves a name or touches the network.

### `close()` lifecycle

`HostApi.close()` (the `HostCallPort.close()` implementation) kills every child
process the API started and closes every open HTTP response. The isolate
transport calls `HostCallPort.close()` from both `drain()` and `kill()`, so a
stopped or crashed extension leaves no orphaned child process or socket. The
`dart:io` seams (`DaemonHostProcess`, `DaemonHostHttpClient`) implement the same
contract and are wired into `DaemonHostApiFactory`.

### Infrastructure

`DaemonHostProcess` runs one `dart:io` `Process` per handle with a
single-subscription stdout/stderr listener feeding an internal buffer and an eof
flag; `readStdout`/`readStderr` drain up to `maxBytes` without awaiting more
input (an empty, not-yet-eof buffer yields `{[], false}`).
`DaemonHostHttpClient` uses `dart:io` `HttpClient`: a streamed request returns
after the headers and buffers the body in the background; a non-streamed request
buffers fully; `readBody` drains like `readStdout`; `close`/`closeAll` close the
responses. `dart:io` stays confined to `infrastructure/`; the application and
domain layers depend only on the seams.

## Consequences

- The frame wire bytes of the existing frames are unchanged; only the op
  vocabulary grows (contracts minor bump, invariant 10).
- A denied call is journalled as `hostCallDenied` and throws
  `HostCallForbidden`, mapped to a `host.error` `forbidden` frame — unchanged
  from ADR-0030.
- `PolicyGate` and taint labels are untouched: the host-call channel is the
  extension→host path, not the model→tool path.
- LSP (M7) and MCP (M8) build their JSON-RPC and MCP clients on this surface
  without further core changes.

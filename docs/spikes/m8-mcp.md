# M8 Step 1: T16 `mcp_dart` client spike

Status: **verified (this container, 2026-12-01).** Records the `mcp_dart`
client API, the stdio and Streamable HTTP transports, the HTTP address rules,
the protocol version negotiation, and how `notifications/tools/list_changed` is
surfaced, before M8 Steps 3–6 build the host process/net capability and the
`alteri_one_ext_mcp` transports. The spike is the gate for T16 in
`docs/spec/open-questions.md` and the first acceptance criterion of
`docs/plan/M8.md`. It revisits [ADR-0002](../adr/0002-mcp-client.md).

## Why

`alteri_one_ext_mcp` must connect external MCP tool servers as AlteriOne tools
(spec section 28.3). Before the extension is built on `mcp_dart` (ADR-0002),
four facts must be proven against a real client rather than assumed from the
specification:

1. the **client API shape** — how a client connects, lists tools, and calls one;
2. the **transports** — stdio (spawn a child) and Streamable HTTP (loopback);
3. the **HTTP address rules** — loopback plaintext allowed, non-loopback TLS
   required (spec section 28.3, "HTTPS ... required for non-loopback");
4. the **protocol version** — the default profile negotiates `2026-07-28`, with
   `2025-11-25` as the legacy fallback (spec section 28.3, "default 2025-11-25
   ... 2026-07-28 ... preview" — see the version note below).

T16 also asks whether `list_changed` is surfaced as a stream or a callback, and
whether `mcp_dart` can meet the API and version needs at all (otherwise the
`dart_mcp` 0.5.2 fallback is recorded). That is a cross-module decision
(contracts + sdk + core + daemon) routed to the `architect` subagent for
sign-off before Step 2 (plan Step 1 flag).

## Version chosen

`mcp_dart` **2.4.4** (published 2026-11-16), pinned as `^2.4.4` in
`extensions/mcp/pubspec.yaml`. The plan named 2.4.3; pub.dev's actual latest is
2.4.4, so 2.4.4 is pinned per the plan's instruction to "check pub.dev for the
actual latest `mcp_dart` and pin that". `mcp_dart 2.4.4` requires Dart `^3.4.0`
and depends on `crypto`, `http`, `meta` — all already in the workspace
resolution. `dart_mcp` 0.5.2 (the cached fallback) was **not** needed: 2.4.4
meets every API and version need recorded below.

> **Dependency approval.** `mcp_dart` is **not** in
> `docs/spec/architecture.md` §4. Adding it to `extensions/mcp/pubspec.yaml` is
> acceptable **for this spike only**; keeping it requires owner approval (plan
> Step 5 flag) and a §4 entry. The spike does not change any other package's
> dependencies.

## The spike test

`extensions/mcp/test/spike_mcp_dart_test.dart` runs two scenarios against a fake
server, and `extensions/mcp/test/spike/fake_mcp_server.dart` is the fake stdio
server it spawns:

1. **stdio, legacy profile** — spawns the fake server as a child
   (`StdioClientTransport` + `StdioServerParameters`), connects with
   `McpProtocol.legacy`, lists tools, calls `echo`, and observes a
   `notifications/tools/list_changed` through a `setNotificationHandler`
   callback. Negotiated version is asserted to be `2025-11-25`.
2. **Streamable HTTP over loopback** — starts a `StreamableMcpServer` on
   `127.0.0.1` (ephemeral port), connects with `McpProtocol.require2026` via
   `StreamableHttpClientTransport`, lists tools, and calls `add`. Negotiated
   version is asserted to be `2026-07-28`.

The test uses `dart:io` because it is a test harness; the production extension
must not (`extensions/AGENTS.md`, spec section 28.3). It calls `markTestSkipped`
when the `dart` binary cannot be resolved, so CI without the SDK still passes.

Run with `flutter pub run test test/spike_mcp_dart_test.dart` in
`extensions/mcp` (in this container `dart test`/`dart pub` hit the workspace
Flutter wall; that is a known environment issue, not a test failure).

## Findings (this container, 2026-12-01)

Environment: Dart SDK 3.14.1 (stable), linux_x64. Package: `mcp_dart 2.4.4`.

### Client API shape

| Fact | Result |
|---|---|
| Construct | `McpClient(Implementation(name:, version:), options: McpClientOptions(protocol: ...))`. |
| Connect | `await client.connect(transport)`; `connect()` calls `transport.start()` and runs the handshake (discovery probe for the stable profile, else `initialize`). |
| List tools | `final r = await client.listTools();` → `r.tools` (each `Tool` has `name`, `description`, `inputSchema`); paginate on `nextCursor`. |
| Call a tool | `await client.callTool(CallToolRequest(name:, arguments:))` → `CallToolResult` with `content` (a `List<Content>`; branch on `TextContent`/`ImageContent`/`EmbeddedResource`/`ResourceLink`) and `isError`. |
| Server capabilities | `client.getServerCapabilities()` (null-safe; check `?.tools != null` before optional calls). |
| Negotiated version | `client.getProtocolVersion()` → the negotiated version after connect (nullable before). `client.protocolVersion` is the *preferred* version, not the negotiated one. |
| Close | `await client.close()` terminates the child (stdio) or closes the HTTP session. |

The API is a thin, typed wrapper over JSON-RPC 2.0; no foreign registry is
involved (the `genkit_mcp` concern in ADR-0002 does not apply).

### Transports

| Transport | Class | Result |
|---|---|---|
| stdio | `StdioClientTransport(StdioServerParameters(command:, args:, environment:, includeParentEnvironment:, ...))` | **works.** Spawns the child, newline-delimited JSON-RPC 2.0 over stdin/stdout, drains stderr. `includeParentEnvironment: false` + `environment:` gives the minimal env `env_allow` needs (Step 7). `maxIncomingMessageBytes` bounds one frame (default 10 MiB). |
| Streamable HTTP | `StreamableHttpClientTransport(Uri, opts:)` | **works over loopback.** Single endpoint, `POST` with `Accept: application/json, text/event-stream`. |
| Stream (in-process) | `IOStreamTransport(stream:, sink:)` | available; useful for unit tests, not used by the spike. |
| Legacy HTTP+SSE | `SseClientTransport` | deprecated (SEP-2596); not used. |

### HTTP address rules (loopback vs TLS)

`mcp_dart` **does not** enforce the loopback-vs-TLS rule on the primary
endpoint URL. `StreamableHttpClientTransport` sends `POST` to the configured
`Uri` as-is (`http.AbortableRequest('POST', _url, ...)`); the only scheme/host
validation in the request path is `_isAbsoluteHttpUriWithoutUserInfoOrFragment`
(http/https, non-empty host, no user info, no fragment). The loopback-vs-TLS
check (`_isLoopbackHost`, "Rejected insecure ... URI") is applied **only to
OAuth** redirect/metadata endpoints, not to the MCP endpoint itself.

Consequence for AlteriOne: the extension/host **must enforce** section 28.3's
rule itself — reject a non-loopback `url` whose scheme is not `https`, allow
loopback `http`. `mcp_dart` gives us `_isLoopbackHost`'s exact semantics to
mirror (`localhost`, `*.localhost`, `::1`, `127.0.0.0/8`). This is a Step 6
requirement and an input to ADR-0033.

### Protocol version

| Profile | Preferred | Result |
|---|---|---|
| `McpProtocol.stable` (default) | `2026-07-28` (`defaultProtocolVersion` == `stableProtocolVersion`) | probes `server/discover`, falls back to legacy `initialize`; the HTTP scenario negotiated **2026-07-28**. |
| `McpProtocol.require2026` | `2026-07-28` | requires 2026-07-28, no fallback; used by the HTTP scenario. |
| `McpProtocol.legacy` | `2025-11-25` (`latestInitializationProtocolVersion`) | initialization-era only; the stdio scenario negotiated **2025-11-25**. |

`previewProtocolVersion` is a deprecated alias for `stableProtocolVersion`
(`2026-07-28`). The spec's "default 2025-11-25" wording (section 28.3) predates
the SDK's 2.3 dual-era default; with 2.4.4 the **default profile prefers
2026-07-28 and falls back to 2025-11-25**. The extension should pin the profile
in configuration (Step 4) rather than rely on the default. Both 2026-07-28 and
2025-11-25 are exercised by the spike.

### `list_changed` mechanism

`notifications/tools/list_changed` is surfaced as a **callback**, registered with
`client.setNotificationHandler<JsonRpcToolListChangedNotification>(Method.notificationsToolsListChanged, handler, factory)` — **not** a stream. The spike
registers the handler before `connect()` and the callback fires when the server
emits the notification. The `factory` argument receives `(params, meta)` and
must build the notification with its **constructor** (`JsonRpcToolListChangedNotification(meta: meta)`), not `fromJson` (which expects the full JSON-RPC
envelope and throws on the params-only map — this was the spike's one real
bug).

Important version nuance: on the **2026-07-28 stateless profile the global
`notifications/tools/list_changed` is suppressed** (`Server.sendToolListChanged`
is a *legacy global* notification gated by `_allowsGlobalLegacyNotification`).
On 2026-07-28 a tool-list change must be delivered through a
`subscriptions/listen` stream (`client.listenSubscriptions(...)` → `McpSubscription.notifications`). The spike demonstrates the callback on the legacy
profile and records the stream path as the 2026-07-28 mechanism. Step 10 must
handle both: a callback on legacy peers, a subscription stream on 2026-07-28
peers. This is an input to ADR-0034 (dynamic tool-list refresh).

## Revisiting ADR-0002 (`mcp_dart` instead of `genkit_mcp`)

ADR-0002 ("MCP client: mcp_dart instead of genkit_mcp", accepted, "revisit
after spike M8") **stands and is confirmed**:

- `mcp_dart 2.4.4` provides the full client surface the extension needs
  (connect / listTools / callTool / close), both transports (stdio + Streamable
  HTTP), and both protocol versions (2026-07-28 default, 2025-11-25 legacy).
- It keeps MCP tools in *our* registry: the client returns plain `Tool` /
  `CallToolResult` objects, so `alteri_one_ext_mcp` maps them to `ToolSpec` and
  routes calls through `PolicyGate` — no foreign registry, exactly the ADR-0002
  rationale for rejecting `genkit_mcp`.
- The `dart_mcp` 0.5.2 fallback is **not** needed.

Two facts the ADR did not anticipate, to be recorded by ADR-0033 (Step 13):

1. the **HTTP address rule is the extension's job** — `mcp_dart` does not
   enforce loopback-vs-TLS on the endpoint (only on OAuth URIs);
2. **`list_changed` is a callback on legacy but a `subscriptions/listen` stream
   on 2026-07-28** — Step 10 must handle both.

ADR-0002 is to be **superseded by ADR-0033** in Step 13, which records this T16
outcome; no change to the "use `mcp_dart`" decision is needed now.

## What this does not do

This is a spike and design record only. It does **not** implement the host
process/net capability (Steps 2–3, needs architect sign-off and owner approval
for the public `packages/` API change), the `mcp` configuration surface (Step
4), or the extension transports (Steps 5–6). It does not touch `PolicyGate`,
taint labels, or any `.g.dart` file. The `mcp_dart` dependency added to
`extensions/mcp/pubspec.yaml` is for the spike and needs owner approval to keep
(plan Step 5).

## Artifacts

- Test: `extensions/mcp/test/spike_mcp_dart_test.dart`,
  `extensions/mcp/test/spike/fake_mcp_server.dart`
- Spec: `docs/spec/integrations-lsp-mcp.md`, section 28.3
- Open check: `docs/spec/open-questions.md`, T16
- Plan: `docs/plan/M8.md`, Step 1
- ADRs (Step 13): ADR-0033 (MCP transport + host process/net capability +
  `env_allow`, supersedes ADR-0002), ADR-0034 (extension configuration delivery
  + dynamic tool-list refresh)
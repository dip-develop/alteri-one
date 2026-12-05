# 28. Integrations: LSP and MCP (MVP)

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

LSP and MCP are part of the MVP. Each is implemented as an extension: `extensions/lsp` (`alteri_one_ext_lsp`) and `extensions/mcp` (`alteri_one_ext_mcp`). The core knows nothing about LSP or MCP. It sees only tools with `ToolSpec`, run capabilities, and taint labels. This keeps principle 2 of section 3.1 intact.

## 28.1 Rules for external servers

- Servers are started only from commands in the owner's configuration. The model cannot choose the command, arguments, address, or environment variables.
- An external server is a process with the user's privileges. It receives a minimal environment: an allowlist of variables (`env_allow`), with values taken only from `${env:...}`. The host resolves each name from the secret store, gated by `host.secret:<NAME>`; the child environment contains only that allowlist (`includeParentEnvironment: false`), and a missing secret fails the start (ADR-0033).
- Permissions are declared in configuration: `process:<id>` to start a process, `net:<host>` for network access (exact host, no wildcard). A server without its permission does not start. A non-HTTPS request to a non-loopback host is rejected before it runs (section 28.3, ADR-0033).
- The host-call surface for a server is the process/net capability of ADR-0033: `process.start`/`write_stdin`/`read_stdout`/`read_stderr`/`kill` and `net.request`/`read_body`/`close`, with binary payloads carried as base64 on the wire and `List<int>` in the extension. Starting a process journals a destructive `processSpawn` host effect before the process runs (invariant 5); a kill does not journal. When the extension is drained or killed the host closes its handles, killing child processes and closing sockets (`close()` lifecycle, ADR-0033).
- Server output is always untrusted (`untrustedOutput: true`) and is truncated to `maxOutputBytes`.
- Crash handling: restart with backoff. After three consecutive crashes the server moves to `stopped`, its tools leave the registry snapshot, and an event is published on the `extensions` topic. Three is lower than the five-crash threshold for a generic extension because an external server is restarted by the host and is more failure-prone; a generic extension keeps the higher threshold.
- The extension host applies a 10-second handshake timeout and a 5-second unload drain (section 11.3).
- Tool names follow the canonical rule in [section 11.5](extensions.md); the MCP-specific normalization is in section 28.3.

## 28.2 LSP: code navigation and diagnostics

Purpose: in `task` mode the agent gets precise navigation and diagnostics from a language server. It does not guess symbols from text.

**Protocol.** JSON-RPC 2.0 over stdio with a `Content-Length` header. The target specification version is LSP 3.18. Batch requests are not used because the specification does not support them. The client is written in-house, with no external dependency (ADR-0004).

**Servers.** For Dart, the server is `dart language-server`. The command runs the Dart SDK analyzer, which speaks LSP over stdin and stdout by default. Other languages are configured the same way, for example `typescript-language-server --stdio`. Dart is verified in the M7 spike ([docs/spikes/m7-lsp.md](../spikes/m7-lsp.md)); other servers are configuration examples verified separately.

The canonical configuration example is in `prompts-config.md` section 14.8.

**Lifecycle.**
1. Start on the first request in a workspace. Send `initialize` with `rootUri` set to the workspace root, then `initialized`.
2. Capability negotiation. The client declares only the capabilities it uses. Position encoding is negotiated: UTF-8 is preferred if the server supports it, otherwise UTF-16, the LSP default (verified against `dart language-server` in [docs/spikes/m7-lsp.md](../spikes/m7-lsp.md)).
3. Document synchronization. `didOpen` on first access, `didChange` with the full text after each agent write, and `didClose` when the run ends. The source of truth is the disk. The LSP's copy lives no longer than the run.
4. Diagnostics. `textDocument/publishDiagnostics` is cached. If the server supports pull diagnostics (`textDocument/diagnostic`), the client uses them. The diagnostics tool waits up to 5 seconds for current results when the server reports that it is still computing.
5. Shutdown. `shutdown`, then `exit`. When the daemon stops, all servers are shut down this way.
6. Cancellation. When a run is cancelled, `$/cancelRequest` is sent.
7. Progress (`$/progress`) is not passed to the model. It is written to the journal.

**Tools.** All results are untrusted.

| Tool | Risk | Purpose |
|---|---|---|
| `lsp__diagnostics` | read | diagnostics for a file or the workspace |
| `lsp__definition` | read | symbol definition |
| `lsp__references` | read | references to a symbol |
| `lsp__hover` | read | symbol description |
| `lsp__symbols` | read | symbols in a file or the workspace |
| `lsp__rename_plan` | read | returns a `WorkspaceEdit` as a plan with an identifier; changes nothing |
| `lsp__code_actions` | read | lists actions; applies nothing |
| `lsp__apply_edit` | write | applies a stored plan by `plan_id`; creates a checkpoint |

**Not exposed.**
- `workspace/executeCommand`: an arbitrary server command, risk `destructive`.
- `workspace/applyEdit` sent by the server: only `lsp__apply_edit` changes files, through `PolicyGate` and with a checkpoint.
- `lsp__apply_edit` accepts only a `plan_id` returned by `lsp__rename_plan` or `lsp__code_actions`. The model cannot supply its own `WorkspaceEdit`. A plan expires if the files change after it was created (checked by hashes).
- Edits outside the workspace roots are rejected.

**Tests.** A fake LSP server covers the protocol: cancellation, positions, encodings, and crashes. The real `dart language-server` on a small project runs in the e2e suite, which `melos run test` runs in full and which soft-skips when no `dart` executable is found (section 23). Confirming the real server in a release is a manual pre-release gate (policy in `e2e/AGENTS.md`), not an excluded test. A test covers a stale `plan_id`.

**Configuration surface.** The `lsp.servers` block is parsed and validated by the daemon (`LspConfigLoader`, section 14.3) and delivered to the extension through `ExtensionContext.config('lsp')` (ADR-0034). Each server entry (`lsp.servers.<id>`) accepts:

- `command`: the executable and its arguments as a single argv list, required and non-empty. The model can neither choose a server nor change its command or environment.
- `languages`: the language identifiers the server handles, for example `[dart]`.
- `root_markers`: files that mark a directory as a project root, for example `[pubspec.yaml]`.
- `permissions`: the grants the server needs, including the `process:<id>` grant to start its process.
- `env_allow`: environment variable **names only**; each value is resolved host-side from `${env:...}` and gated by `host.secret:<NAME>`, and every name must be a subset of the server's `host.secret` grants (a name without a matching grant is rejected).
- `start`: `on_demand` (start on the first request in a workspace).
- `idle_shutdown`: how long an idle server stays up before it is shut down, for example `10m`; omit to keep it running until the daemon stops.

An unknown key is rejected (fail-closed). No `${env:...}` substitution happens at parse time: `env_allow` names are preserved literally and the host resolves them from the secret store when it spawns the server (section 28.1, ADR-0033).

## 28.3 MCP: external tool servers

Purpose: connect external MCP servers as tools. This is a bridge to the MCP ecosystem that gives external servers no trust in the core.

**Implementation.** `alteri_one_ext_mcp` is built on `mcp_dart` (protocol SDK). The default profile prefers protocol version 2026-07-28 and falls back to the legacy `initialize` era (2025-11-25). The version is not configurable in the MVP: `McpServerConfig.protocolVersion` is never populated and the configuration schema rejects a protocol key (T16, closed). `genkit_mcp` is not used in the MCP path: it registers MCP tools in the Genkit registry, which bypasses the extension registry and policy (ADR-0002).

**Transports.**
- `stdio`: `command` and `args` from configuration, with the `process:` permission. The server runs under the ADR-0033 process host-call capability (`process.start`/`write_stdin`/`read_stdout`/`read_stderr`/`kill`), with a minimal `env_allow` environment resolved host-side.
- Streamable HTTP: `url` from configuration, with the `net:` permission (exact host). HTTPS is required for non-loopback addresses; loopback (`localhost`, `*.localhost`, `::1`, `127.0.0.0/8`) may use plain HTTP. The gate is enforced host-side before the request runs (ADR-0033, section 28.1).

**Used in the MVP.** `tools/list`, `tools/call`, and the notification `notifications/tools/list_changed`. Resources and prompts are not used in the MVP. MCP prompts are third-party instruction text. Resources are a candidate for a context provider after the MVP.

The canonical configuration example is in `prompts-config.md` section 14.7.

**Configuration surface.** The `mcp.servers` block is parsed and validated by the daemon (`McpConfigLoader`, section 14.3) and delivered to the extension through `ExtensionContext.config('mcp')` (ADR-0034). Each server entry (`mcp.servers.<id>`) accepts:

- `transport`: `stdio` or `http` (streamable HTTP).
- `command`: the executable and its arguments as a single argv list, required for `stdio`.
- `args`: additional arguments appended to `command` (`stdio`).
- `url`: the endpoint, required for `http`.
- `permissions`: the grants the server needs, for example `process:<id>`, `net:<host>` (exact host), and `host.secret:<NAME>`.
- `env_allow`: environment variable **names only**; each value is resolved host-side from `${env:...}` and gated by `host.secret:<NAME>`, and every name must be a subset of the server's `host.secret` grants (a name without a matching grant is rejected).
- `tools.default_risk` and `tools.overrides`: the owner sets each tool's risk; an override may raise a risk, never lower it below `default_risk` (section 14.3 step 5).
- `max_output_bytes`: the per-server cap on a text result block before truncation.

No `${env:...}` substitution happens at parse time: `env_allow` names are preserved literally and the host resolves them from the secret store when it spawns the server (section 28.1, ADR-0033). An unknown key is rejected (fail-closed).

**Rules.**
- The owner sets each tool's risk in configuration (`default_risk` and `overrides`). Server hints (`readOnlyHint`, `destructiveHint`, and other annotations) are advisory only. They never lower the risk.
- Tool name: the MCP-specific form of the rule in section 11.5 is `mcp__{server}_{tool}`. The server and tool names are normalized to `[a-z0-9_]`. If the result is longer than 48 characters, a short hash is appended. A name collision is a loading error.
- Input is validated against the JSON Schema sent by the server, before the call. A violation is returned to the model as `invalid_arguments`.
- Results: text blocks are truncated to `maxOutputBytes`. Image and binary blocks are stored as artifacts (section 15.6) and are not inlined into the context.
- The process environment contains only `env_allow` variables. Values come from `${env:...}` and require the `host.secret` permission.
- Connection: at extension load. Reconnection uses backoff. A `list_changed` notification refreshes the tool snapshot. A crash removes the tools from the snapshot.
- Protocol version: if the server does not support an agreed version, the connection is rejected with a clear error.
- Only the extension load or the configuration can start an MCP server. The model cannot connect a server.
- Taint: MCP tool output marks the run, like any untrusted source (section 8.2).

**Tests.** A fake stdio server covers: risk mapping, schema validation, `env_allow` (the server does not see variables outside the list), output tainting, `list_changed`, rejection of an unsupported version, and name collisions.

## 28.4 Related sections

- Tools and rights: section 8.2. Registry snapshot and `PolicyGate`: section 9.
- Checkpoints for `lsp__apply_edit`: section 29.2.
- Server configuration: section 14. Permissions and HTTP addresses: section 17.
- Tests: section 23. Open verifications: section 25.

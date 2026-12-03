# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.3.0

- Read the server list from the host-delivered `mcp` configuration block
  (M8 Step 4; Option B): `McpExtension` no longer takes `servers` at
  construction; it parses its own block through `ExtensionContext.config('mcp')`
  in `register`, so the same source runs built-in and loaded. Add
  `parseMcpServers`, which parses the block JSON into `McpServerConfig` values
  and rejects an unknown key, a missing `command`/`url`, or an override that
  lowers the default risk (fail-closed).
- Enforce `env_allow` for spawned stdio servers (M8 Step 7): the child
  environment contains only the allowlisted names, each resolved host-side from
  `${env:...}` and gated by `host.secret:<NAME>`; an unlisted variable is never
  passed and a missing secret fails the load.
- Map MCP tools to `Risk` from configuration (M8 Step 8): `default_risk` and
  per-tool `overrides` set each tool's risk; server hints (`readOnlyHint`,
  `destructiveHint`) are advisory only and never lower it; a name collision is a
  load error.
- Treat MCP output as untrusted (M8 Step 9): tools declare `untrustedOutput`,
  text is truncated to `maxOutputBytes` by the core loop, and image/binary
  blocks are stored as artifacts through the host artifact capability and never
  inlined.
- Handle `notifications/tools/list_changed` (M8 Step 10): subscribe and refresh
  the tool snapshot on receipt (legacy callback and 2026-07-28
  `subscriptions/listen`), and remove a server's tools after three consecutive
  crashes, reporting the crash to the host.

## 0.2.0

- Add the MCP client transports: stdio (through the host process capability)
  and Streamable HTTP (through the host HTTP capability), built on `mcp_dart`
  `^2.4.4`. Connect configured servers at extension load, register their tools
  as `mcp__{server}_{tool}` `ToolSpec`s, and route `tools/call` through the
  host. A name collision or an unsupported protocol version is a load error.
  The production extension never touches `dart:io` or `package:http`.

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

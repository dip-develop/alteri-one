# 0034. Extension configuration delivery

- Status: Accepted
- Date: 2026-12-02

## Context

M5 gave an extension a registration surface (`ExtensionContext`,
[ADR-0024](0024-extension-sdk-public-api.md)) and ADR-0030 a host-call channel,
but neither carries the owner's per-extension configuration to the extension.
M8 needs the `mcp` block of section 28.3 (`mcp.servers`) to reach
`alteri_one_ext_mcp`, and the same extension source must run built-in (compiled
into the binary) and loaded (an AOT module the daemon spawns)
([ADR-0007](0007-aot-extension-loading.md), section 11.6 of
`docs/spec/extensions.md`). The M8 Step 2 design asked how the block reaches the
extension: a new `ExtensionContext` accessor, or the owner's approval file.

Two constraints shape the answer. The core must never import an extension
(AGENTS.md invariant 1), so the hand-off is a serializable value, not a core
object. And the daemon already validates the block through the section 14.3
pipeline before any extension sees it, so delivery must not re-run or duplicate
that validation.

## Decision

**Option B: a generic, daemon-injected configuration accessor plus an additive
`config` frame.**

`ExtensionContext` gains `Object? config(String block)`: it returns the
validated JSON map the host delivered for a named configuration block (for
example `mcp`), or `null` when the host sent none. The value is a plain JSON map
the extension parses itself; core objects never cross the boundary (section 11.5).

The delivery mechanism differs only in transport, never in shape:

- **Loaded mode** — `packages/contracts` gains an additive `ConfigFrame`
  (`kind`/`block`/`config`, kind string `config`). After the `hello` handshake
  the host sends one frame per configuration block, before the extension
  registers. `runExtension` defers `register` until the first non-`config` frame,
  so an extension reads its configuration in `register`; an older host that sends
  no `config` frame still registers on the first `call`.
- **Built-in mode** — the composition root builds the `BuiltInExtensionContext`
  after `Daemon.load` and the daemon injects the parsed blocks (a
  `Map<String, Object?>` keyed by block name); `config(block)` reads that map.

The daemon owns the block: `McpConfigLoader` parses and validates the `mcp` block
(section 14.3), and `mcpBlockFromSpecs` serializes the core-owned `McpServerSpec`
list back into the `{'servers': {id: {...}}}` JSON map the host delivers. The
extension (`parseMcpServers`) parses its own block and rejects an unknown key, a
missing `command`/`url`, or an override that lowers the default risk (fail-closed).
No `${env:...}` substitution happens at parse time; `env_allow` names are
preserved literally and the host resolves them from the secret store at spawn
([ADR-0033](0033-process-net-host-call.md)).

## Alternatives

- **The approval file.** The extension reads its configuration from the owner's
  approved extension file. Rejected: that file is the approved *subset of the
  manifest* (section 14.1), not the daemon's merged configuration; overloading it
  would couple approval to configuration and force a loaded extension to read a
  file it has no direct access to.
- **Composition-root YAML read.** The build entry point reads `alterione.yaml`
  and passes the block. Rejected: a loaded extension is spawned by the daemon, a
  separate process from the build, so the build cannot deliver it; and it would
  duplicate the section 14.3 validation in the composition root instead of the
  daemon config loader.
- **A per-extension typed accessor (for example `mcpConfig()`).** Rejected: it
  would make the SDK depend on every extension's block type and defeat the
  "core never imports extensions" rule; one generic `config(block)` keeps the SDK
  extension-agnostic.

## Consequences

- `packages/contracts` (minor) gains `ConfigFrame`; `packages/sdk` (minor) gains
  `ExtensionContext.config`; `extensions/mcp` (minor) parses its own block and no
  longer takes `servers` at construction.
- Backward compatible: an older host that sends no `config` frame leaves
  `config(block)` returning `null`, and an older extension ignores an unknown
  `config` frame.
- The extension owns parsing and the fail-closed checks of its own block; the
  daemon validates the block against the schema and the section 14.3 semantic
  rules before delivery, so validation is not duplicated.
- The core hands over a JSON map derived from `McpServerSpec`; it never imports
  `extensions/mcp` (invariant 1).
- Residual: the block is delivered once at load, so a configuration change
  requires an extension reload; dynamic reconfiguration is out of scope for the
  MVP. The dynamic tool-list refresh (`notifications/tools/list_changed`) is a
  separate concern handled by the extension at runtime, not by re-delivering the
  block.
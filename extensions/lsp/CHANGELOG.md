# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.3.0

- `LspExtension` now has a non-const no-arg constructor: the workspace root is no
  longer constructor-supplied but read lazily per call from
  `ExtensionContext.workspaceRoot()` (M7 Step 8; requires `alteri_one_sdk`
  0.7.0). The mutable per-registration engine is a `final` field, so Dart forbids
  a `const` constructor; a single instance still serves every run, and a tool
  call outside a run with a root throws rather than guessing one.

## Unreleased

- Add the LSP lifecycle (`LspServer`): `initialize`/`initialized` with
  `rootUri`, capability + position-encoding negotiation (UTF-16 default, UTF-8
  when advertised), `didOpen`/`didChange`/`didClose` document synchronization
  from disk, `shutdown`/`exit`, idle shutdown, and crash backoff to `stopped`
  after three crashes. Add the `lsp.servers` config parser (`LspServerConfig`).
  `LspExtension` reads its servers through `ExtensionContext.config('lsp')` in
  `register`; the constructor no longer takes `servers`.
- Register the read-only tools `lsp__diagnostics`, `lsp__definition`,
  `lsp__references`, `lsp__hover`, `lsp__symbols` (risk `read`,
  `untrustedOutput: true`) and `lsp__rename_plan` / `lsp__code_actions` (risk
  `read`, change nothing, return a `plan_id` stored in an in-run plan store).
- Add `lsp__apply_edit` (risk `write`): applies only a stored plan by
  `plan_id`, rejects a stale plan by re-hashing the affected files, rejects any
  path outside the workspace root, and writes each file through the host write
  path so a checkpoint is flushed before the first change.
- Add the in-house JSON-RPC 2.0 client (`JsonRpcClient`): `Content-Length`
  framing (tolerating a `Content-Type` header), request/response correlation by
  id, notification send, `$/cancelRequest`, `$/progress` surfaced to a sink, and
  malformed-frame handling. Pure Dart over the host process streams; no
  `dart:io`.

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

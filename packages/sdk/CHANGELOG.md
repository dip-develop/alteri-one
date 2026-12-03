# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.7.0

- Add `ExtensionContext.workspaceRoot()`: returns the current run's workspace
  root, or `null` outside a task run (a chat run, or before any run exists)
  (M7 Step 8; owner-approved Option A). The built-in `BuiltInExtensionContext`
  resolves it from the ambient `RunHostScope`; the loaded `_Context` returns
  `null` (fail-closed) because the AOT module is registered before any run and
  the frame protocol carries no root. **Additive change** for
  `ExtensionContext` implementers (a default is not possible on an interface).

## 0.6.0

- Add `ExtensionContext.config(String block)`: returns the validated JSON map the
  host delivered for a configuration block (for example `mcp`), or `null` when
  the host sent none (M8 Step 4; Option B). In loaded mode the host delivers the
  block in a `config` frame after the `hello` handshake, before `register` runs;
  in built-in mode the build entry point passes the map to the context
  constructor. `runExtension` now defers `register` until the first non-`config`
  frame so an extension reads its configuration in `register`; an older host that
  sends no `config` frame still registers on the first `call`. **Additive
  change** for `ExtensionContext` implementers (a default is not possible on an
  interface); the built-in `BuiltInExtensionContext` implements it. Requires
  `alteri_one_contracts` 0.6.0.
- Add `artifactStore` to the public `HostClient` interface: it stores binary
  content as an immutable, content-addressed artifact and returns its
  `{sha256, size}` reference (docs/spec/storage.md, section 15.6). **Breaking
  change** for external `HostClient` implementers, which must add the method;
  the built-in `HostApiClient`/`_ScopedHostClient`/`_DenyHostClient` and the
  loaded `_FrameHostClient` implement it. Requires `alteri_one_contracts` 0.6.0.

## 0.5.0

- Add the process and HTTP host-call surface to `HostClient` (ADR-0033):
  `processStart`/`processWriteStdin`/`processReadStdout`/`processReadStderr`/
  `processKill` and `netRequest`/`netReadBody`/`netClose`, with the JSON-native
  result types `ProcessHandle`, `ProcessRead`, `NetHandle`, `NetResponse`, and
  `NetRead` (defined here, not in core). The SDK owns base64 encoding/decoding:
  `data_b64` on the wire maps to `List<int>` in the SDK. Implemented in both the
  loaded `_FrameHostClient` and the built-in `HostApiClient`/`_ScopedHostClient`/
  `_DenyHostClient`, so the same source runs in both modes. Requires
  `alteri_one_contracts` 0.6.0.

## 0.4.0

- Add the extension→host call channel (ADR-0030): a `HostClient` interface
  (`read`/`write`/`create`/`delete`/`list`/`search`/`shell`/`secret`/
  `netGet`/`memoryStore`/`memoryRecall`, JSON-native values only) exposed as
  `ExtensionContext.host`, and a `HostCallException` for a refused or failed
  call. In loaded mode the calls travel as `host.request`/`host.result`/
  `host.error` frames; the runtime tracks concurrent requests by correlation
  id. Requires `alteri_one_contracts` 0.5.0.

## 0.3.0

- `runExtension` and `ExtensionRuntime` now construct and parse the typed
  schemantic frame models from `alteri_one_contracts` (`CallFrame`,
  `CallResultFrame`, `CallErrorFrame`, `CancelFrame`) instead of hand-rolled map
  literals. The wire bytes are unchanged; the `hello` frame keeps its native
  `{kind, port}` shape because the reply `SendPort` is not JSON-serializable
  (ADR-0022). Requires `alteri_one_contracts` 0.4.0.

## 0.2.0

- Add the author API: `AlteriOneExtension`, `ExtensionContext`, the `ToolHandler`
  and `OnEvent` typedefs, and the loaded-mode `runExtension` entry point with
  `call`/`call.result`/`call.error`/`cancel` framing over `dart:isolate`.
  `provideMemoryBackend` is a deferred seam (opaque handle) until `MemoryPort`
  lands in `contracts` (M5 Step 14).

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

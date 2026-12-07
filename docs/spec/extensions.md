# 11. Extensions

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 11.1 Model

An extension is a separate AOT module. The core loads it through `Isolate.spawnUri`. The transport sits behind the `ExtensionTransport` interface. Loading an AOT module with `Isolate.spawnUri` on Dart 3.14 is verified ([ADR-0007](../adr/0007-aot-extension-loading.md)); Linux is verified and macOS and Windows are a manual gate.

The host implements the `ExtensionTransport` port and the `IsolateExtensionTransport` (handshake, newline-delimited `{v:1,kind:...}` framing modelled as schemantic frames, [ADR-0022](../adr/0022-extension-message-frames-schemantic-models.md)), the host-side `HostApi` with per-call permission checks ([ADR-0023](../adr/0023-host-api-permissions-secret-delivery.md)), the author SDK ([ADR-0024](../adr/0024-extension-sdk-public-api.md)), `alterione build` ([ADR-0025](../adr/0025-alterione-build-codegen-subprocess-contents.md)), Ed25519 signing ([ADR-0026](../adr/0026-ed25519-signing-key-storage-canonical-json.md)), the contracts additions ([ADR-0027](../adr/0027-contracts-observes-state-topic-manifest-schema.md)), and the memory backend registry ([ADR-0028](../adr/0028-memory-backend-registry.md)). LSP and MCP are extensions (section 28) and the workspace extension is built in ([ADR-0040](../adr/0040-official-build-contents.md)).

Capability kinds: `tools`, `triggers`, `channels`, `context`, `memory` (backend), and `skills`. An extension implements any subset.

LLM providers are not extensions (section 12).

## 11.2 Handshake

1. The host reads the module's sidecar manifest and module bytes and verifies the signature, the sha256 hash, and the trust anchor **before** spawning. `Isolate.spawnUri` runs the module's `main` immediately, so a module that does not verify is rejected without executing.
2. The host calls `Isolate.spawnUri(aotUri, [], hostPort, onExit: exitPort, errorsAreFatal: true)`.
3. The extension replies with `hello`: its own `SendPort` and the list of `ToolSpec`, triggers, and channels.
4. The host verifies the manifest again after `hello` (identity and TOCTOU defence) and checks the permissions in `extensions/*.yaml`. It registers only what the manifest declares and the owner has approved.
5. Routes to the extension are not registered until the pre-spawn verification, the `hello`, and the post-`hello` re-verification have all passed.

## 11.3 Lifecycle

```text
discovered → verified → spawned → active → draining → stopped
                 ↓          ↓                  ↓
             rejected   handshake-timeout   crashed → restart (backoff) or stopped
```

- **Load.** Verify the signature and the sha256 hash against the sidecar, then spawn, receive `hello` within 10 seconds, re-verify the manifest, and admit: before registering the extension the registry re-checks the profile's `tool_risks` overrides against the declared risk of each tool the manifest provides (every loaded tool is `Risk.external` until the manifest carries a per-tool risk; [section 14.3](prompts-config.md), [ADR-0043](../adr/0043-extension-load-risk-admission.md)). A rejected admission kills the module before anything is registered, so no tool is served and the load is reported `crashed`. After admission it publishes a new routing snapshot. The reference swap is atomic: Dart is single-threaded within an isolate.
- **Unload.** Remove the routes from the new snapshot. Wait for in-flight calls up to 5 seconds. Then kill the isolate.
- **Update.** AOT modules are not patched in place. A new version is a new file. Loading v2 next to v1, switching the routes, and draining v1 is a design target, not implemented today: a load of an id that is already `loaded`, `draining`, or `crashed` is rejected. A `stopped` id can be loaded again: unloading leaves the last lifecycle in the registry for diagnostics, so a load is a fresh spawn rather than a duplicate ([section 16.3](api.md)).
- **Name conflict.** Two extensions declaring the same tool name: loading the second one is rejected.
- **Restart.** After a crash, restart with backoff. After five consecutive crashes the extension moves to `stopped`, and an event is sent to the API. LSP and MCP servers stop after three consecutive crashes (section 28.1): external servers are restarted by the host and are more failure-prone, so they get the lower threshold, while a generic extension keeps the higher one.

## 11.4 Trust and permissions

- An isolate is not a sandbox. An extension in the same process can see the host's memory, read files, and call FFI. Therefore only signed extensions that the owner has explicitly approved are loaded.
- Permissions: `net:<host>`, `host.memory.read`, `host.memory.write`, `host.secret:<NAME>`, `host.fs:<path>`. The host API checks the permission on every call; the effective set is `manifest.permissions ∩ extensions/<id>.yaml`, and a denied call is journalled and returns `call.error` `forbidden` (ADR-0023).
- A loaded extension's `host.request` is resolved at run time from the run scope the call started under (ADR-0048). The static owner-approved grant is the permission set; the run contributes the root confinement, the run id, the journal and checkpoint seams, and the shell allowlist. A call is served only when exactly one non-closed run has a call in flight on that extension: outside any run, after the run finishes, or while two runs are open on the same extension, the answer is `forbidden`. The loaded extension never receives the built-in `workspace` grant.
- The run's root confines the file system: a static `host.fs` grant can be narrowed by the run but never widened. In a run with no workspace the extension keeps its static grant and gets no file-system root, so an operation that reaches the file system answers `invalid_path`.
- Secrets never enter the model context. An extension receives a secret value through `host.secret` only when it holds the permission.
- The signing algorithm is Ed25519 over the canonical JSON of the manifest, using the `cryptography` package; the private key is a `0600` file outside the repository (T19 fallback, OS keyring deferred). For personal builds, the signing key belongs to the owner. The procedure for issuing, rotating, and revoking keys for public releases is described in [`docs/security/signing.md`](../security/signing.md) (ADR-0026).
- A loaded module is the AOT snapshot `<module>` plus a sidecar manifest `<module>.json`, for example `weather.aot` and `weather.aot.json`. The extension id comes from the verified manifest, never from the file name.
- The sidecar is a build artefact. `alterione build` compiles the module and `tools/signing build-module` writes `<id>.aot.json` with `sha256`, `key_id`, and `signature`; an author does not write or sign it (section 11.7, [ADR-0046](../adr/0046-extension-declaration-and-module-build.md)).
- The trust set is `<config>/trust.yaml`; a manifest `key_id` selects exactly one entry. A missing file, malformed YAML, an unknown key, a duplicate `key_id`, a public key that is not 32 hex bytes, or an unparsable `not_after` leaves the verifier trusting nothing (fail closed) and records the secret-free reason for `doctor`. A `status: revoked` entry stays in the anchor with a past `not_after`, so a manifest that still names it fails `revokedKey`; removing the entry fails `unknownKey` (docs/security/signing.md, [ADR-0044](../adr/0044-extension-trust-anchor-and-verifier-package.md)).
- At startup the daemon installs the signing-backed verifier, the owner-approval reader, and the isolate transport **before** the first `ExtensionsBloc` is built, then scans `<data>/extensions` for sidecar/module pairs. A sidecar without a module, or a pair whose hash, signature, key id, or expiry does not verify, is skipped and recorded; it is never handed to the bloc or served. A missing or invalid trust file never aborts startup: the daemon starts in a fail-closed state.

## 11.5 Author SDK

An extension author works only with `ToolSpec` and a handler function. The handshake, timeouts, and error handling are provided by `runExtension`.

```dart
// extensions/alteri_one_ext_weather/bin/main.dart
import 'dart:isolate';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';

Future<void> main(List<String> args, SendPort host) => runExtension(host, (ext) {
      ext.tool(
        ToolSpec.defaults(
          name: 'forecast',
          llmName: 'weather__forecast',
          description: 'Weather forecast for 1–7 days for a city. Call for weather questions.',
          risk: Risk.external,
          inputSchema: {
            'type': 'object',
            'properties': {
              'city': {'type': 'string'},
              'days': {'type': 'integer', 'minimum': 1, 'maximum': 7},
            },
            'required': ['city'],
          },
        ),
        (input) async => {'city': input['city'], 'summary': 'rain, 12 °C'},
      );
    });
```

The spec's `llmName` is `{extId}__{name}`, for example `weather__forecast`; a built-in spec supplies it and the host derives the same value for a loaded extension. Allowed characters: `[a-z0-9_]`, up to 48 characters. The internal route stays `weather.forecast`. A loaded tool is declared with `Risk.external`; the profile side of the rule, and the per-tool risk it will gain, are in section 14.3.

An extension that ships as a runtime module declares its static identity in `<package>/extension.yaml` (section 11.7). Its `register` must be declarative and config-independent: the build runs it under a recording harness whose `config(block)` throws `StateError` and whose `workspaceRoot()` returns `null`, so a registration that depends on configuration is invisible to the signed manifest. Configuration can still be read inside a tool handler at run time. Only configuration, the workspace root and host calls are structurally refused during recording; any other ambient state (`Platform.environment`, the current directory, the clock, files, FFI, static mutable state) is the author's responsibility.

## 11.6 Integration modes: built-in and loaded

An extension can be connected in two ways. The source code is the same.

| | Built-in (compile-time) | Loaded (runtime, AOT) |
|---|---|---|
| How it reaches the binary | a package listed in `distribution.yaml`, called from the entry point | a signed `.aot` file loaded through `Isolate.spawnUri` |
| Dependency versions | resolved together with the core | its own, isolated |
| Performance | direct call, no serialization at the isolate boundary | serialization on every call |
| Update | rebuild the binary | replace the file, no rebuild |
| Trust | trusted code of the build | signature and permission check on every load |
| Typical use | the main set, personal builds | third-party extensions, experiments, updates between releases |

The same extension code (API names are illustrative; the final ones are in `alteri_one_sdk`):

```dart
// extensions/weather/lib/weather.dart
final class WeatherExtension implements AlterioneExtension {
  const WeatherExtension();

  @override
  void register(ExtensionContext ctx) {
    ctx.tool(forecastSpec, _forecast);
    ctx.observe(Topic.runs, _onRun);
  }
}
```

- Built-in mode: the build's entry point calls `register` directly.
- Loaded mode: the AOT entry point calls `runExtension(host, (ctx) => const WeatherExtension().register(ctx))` from `alteri_one_sdk`.

Rules:
- An extension must not assume it runs in the same process as the core. There are no shared mutable singletons and no direct calls into the core.
- A runtime-loaded extension needs `<package>/extension.yaml` with `entry`. Its `register` must be config-independent (section 11.5), so loaded-mode MCP and LSP, which register one tool per configured server, are not representable in a static manifest and stay built in.
- Tool names are unique across the whole build (the rule in section 11.5). A loaded extension with a name that is already taken is rejected.
- A built-in extension runs in the main isolate. Running one in its own isolate (a configuration option) is a design target, not implemented today.
- The `workspace__shell` tool gets `host.shell` only when the profile's `shell_allowlist` is non-empty. With a non-empty list the host boundary rejects a command whose argv does not start with an allowlisted prefix; with an empty list shell is not granted at the permission check. The risk downgrade to `write` is deferred ([ADR-0030](../adr/0030-host-call-channel.md), [ADR-0039](../adr/0039-shell-allowlist-enforcement.md)).

## 11.7 Personal builds

A personal build is a binary with a chosen set of extensions and providers. Its contents are described in YAML.

```yaml
# distributions/home/distribution.yaml
name: home
version: 1.0.0
mode: local                          # local or remote (section 18.6)
providers:
  - package: alteri_one_provider_llama_cpp
    version: ^1.0.0
extensions:
  - package: alteri_one_ext_weather
    version: ^1.0.0
    load: built_in                   # compiled into the binary
  - package: alteri_one_ext_workspace
    version: ^1.0.0
    load: built_in
  - package: acme_finance
    version: ^0.3.0
    load: runtime                    # signed AOT module, loaded without rebuilding
defaults:
  profile: assistant
```

The `defaults.profile` field is parsed by the schema but is not consumed by codegen or the daemon (post-MVP).

The command `alterione build distributions/home [--key-id <id>] [--install]` (in `runtime/bin`, [ADR-0025](../adr/0025-alterione-build-codegen-subprocess-contents.md), [ADR-0046](../adr/0046-extension-declaration-and-module-build.md)):
1. Validates the YAML against the schema and checks that the package versions are available.
2. Generates `pubspec.yaml` and `bin/main.dart` in `build/distributions/home/`. The generated `bin/main.dart` is the only place the built-in extensions and providers are named; `runtime/bin` itself never imports an extension. For each `load: runtime` entry it also reads `<package>/extension.yaml` and generates `build/distributions/home/modules/<id>/` with a `pubspec.yaml`, a `bin/main.dart`, and a `tool/record.dart`.
3. Resolves dependencies. A version conflict between built-in packages is reported with a clear message.
4. Compiles the binary (`dart build cli`, with `dart compile exe` as the T11 fallback where `dart build cli` is unavailable). `dart build cli` writes `build/bundle/bin/main` and `build/bundle/lib/libdartaotmain.so`; the launcher resolves the snapshot from `../lib/`, so the two must ship together.
5. Builds each runtime module: `dart pub get` in the module package, `dart run tool/record.dart` to record what `register` declares, `dart compile aot-snapshot bin/main.dart`, then the manifest assembled from the declaration and the record is signed by `tools/signing build-module` into `build/distributions/home/extensions/<id>.aot` and `<id>.aot.json`.

A runtime extension's declaration is read from its package:

```yaml
# extensions/weather/extension.yaml
id: weather
entry: WeatherExtension
permissions: []
# Optional; the build fails when it disagrees with what register records.
provides:
  tools: [forecast]
  memory_backend: false
```

`id` must match `^[a-z][a-z0-9_]{0,31}$`, `entry` must be a Dart class name, and every permission must be one the host API checks. `provides` may carry `tools`, `triggers`, `channels`, `context`, `memory_backend`, and `skills`; the build compares `tools` and `memory_backend` against the record and fails on a mismatch, and takes `triggers`, `channels`, `context`, and `skills` from the declaration.

The recording harness constructs `entry` and calls `register` on a context where `config(block)` throws and `workspaceRoot()` returns `null`, so `register` must be config-independent (section 11.5). A manifest therefore cannot describe per-configuration registrations: loaded-mode MCP and LSP stay unsupported (section 11.6). A loaded extension's `workspaceRoot()` staying `null` is post-MVP ([ADR-0054](../adr/0054-loaded-workspace-root-post-mvp.md)).

`--key-id <id>` is required as soon as the distribution has a `load: runtime` entry. The id selects the trust-anchor key and is part of the signed payload; `build-module` fails with exit 5 for a key id `<config>/trust.yaml` does not name, a revoked key, or a private key that does not match. `--install` is opt-in: after every module built and verified, the build copies `<id>.aot` and `<id>.aot.json` to `<data>/extensions`. It never creates `<config>/extensions/<id>.yaml`, which the owner writes to approve the extension; without `--install` the data directory is untouched.

A runtime module must be a workspace package: the build generates a module package that path-depends on the extension and reads its version from the workspace scan. The `acme_finance` entry above is illustrative; a hosted package cannot be built as a runtime module today.

The `minimal` build contains only chat and no extensions. The `official` build ships the built-in `workspace`, `memory_hive`, `weather` (a reference example), `mcp`, and `lsp` ([ADR-0040](../adr/0040-official-build-contents.md)).

`ExtensionContext` also exposes `workspaceRoot()` ([ADR-0035](../adr/0035-run-scoped-workspace-root-accessor.md)): it returns the current run's workspace root, or `null` outside a task run. The built-in context resolves it from the ambient `RunHostScope` (ADR-0030); the loaded context returns `null` (fail-closed, post-MVP: [ADR-0054](../adr/0054-loaded-workspace-root-post-mvp.md)). A built-in extension with a non-const constructor (for example `McpExtension`, `LspExtension`) is registered by the generated `bin/main.dart` without `const`.

`alterione doctor` reports the distribution check as `skipped` because the binary does not carry its build-time `distribution.yaml`, so the running daemon has nothing to compare against. Comparing the binary's contents with `distribution.yaml` and reporting a mismatch is not implemented.

The host-call surface (section 11.5, ADR-0030) also carries a process and network capability (ADR-0033): `process.start`/`write_stdin`/`read_stdout`/`read_stderr`/`kill` and `net.request`/`read_body`/`close`, with a minimal `env_allow` environment resolved host-side and exact `process:<id>` / `net:<host>` permissions. LSP and MCP (section 28) are built on it; a stopped extension's child processes and sockets are closed through the `close()` lifecycle.

A loaded extension's host calls resolve against the run that called it (ADR-0048): the owner-approved grant is attached when the extension loads, and each run supplies its root, run id, journal and checkpoint seams, and shell allowlist. A call outside a run, after it, or while two runs are open on the same loaded extension is `forbidden` (section 11.4).

## 11.8 Integrations in the MVP

LSP and MCP are implemented as extensions and are described in section 28. Both use the same mechanisms for tools, rights, and taint labels as any other extension.

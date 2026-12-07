# 0046. Extension declarations and the runtime-module build

- Status: Accepted
- Date: 2026-12-06

## Context

`alterione build` was specified to compile and sign `load: runtime` extensions
(section 11.7 of `docs/spec/extensions.md`, ADR-0025), but the implementation
did not produce a module:

- Step 5 signed a sidecar that no step created. It called `tools/signing sign`
  on `build/distributions/<name>/<package>.aot.json`, yet nothing compiled an
  `.aot` file and nothing wrote the unsigned manifest, so the signer could only
  fail.
- No AOT compile existed for a runtime extension: `dart compile aot-snapshot`
  was never run, and the build had no package to run it on.
- There was no declaration source. An extension package carried no static
  identity, so the build could not know the module id, the entry class whose
  `register` to record, or the permissions to sign. The id was guessed from the
  package name.
- `--key-id` defaulted to `owner`. A default trust anchor has no such key, so a
  build with a runtime extension signed with an id the verifier rejects; the
  owner had no reason to supply the id because the failure only surfaced later
  at load time.
- `dart build cli` had never been exercised as an AOT host. The M5 spike proved
  `Isolate.spawnUri` from a `dart compile exe` binary, but ADR-0025 had since
  made `dart build cli` the primary host, and that artefact is a bundle rather
  than one executable.

The decision has to cover four things at once: where the static declaration
comes from, how the runtime-provided manifest is discovered without trusting a
hand-written file, how the module is compiled and signed, and how the owner gets
the verified pair into `<data>/extensions`.

## Decision

An extension that ships as a runtime module declares itself once, in
`<package>/extension.yaml`: `id`, `entry` (the class with `register`),
`permissions`, and an optional `provides` block. The build validates it with the
same schemantic pipeline as `distribution.yaml` (unknown keys rejected, id and
class name checked, every permission checked against the host API grammar). The
declaration is the only static source; it is not repeated in
`distribution.yaml`.

For each `load: runtime` entry, `alterione build` generates
`build/distributions/<name>/modules/<id>/` from that declaration: a
`pubspec.yaml` with path dependencies, a `bin/main.dart` that calls
`runExtension`, and a `tool/record.dart` harness. It then resolves the module
with `dart pub get`, runs `dart run tool/record.dart` to record what `register`
declares, compiles `dart compile aot-snapshot bin/main.dart`, assembles the
unsigned manifest from the declaration and the record, and signs it with
`tools/signing build-module` into
`build/distributions/<name>/extensions/<id>.aot` and `<id>.aot.json`. The
record is the runtime half of the manifest (`tools`, `observes`, memory
backend); the declaration is the static half. When the declaration also lists
`provides.tools` or `provides.memory_backend`, the build fails unless they match
the record. The `sdk`, `target` and `contract` fields are informational: the
build records them for diagnostics, but the verifier does not compare them
against the host or the workspace.

The recording harness is the authoring contract: it constructs the entry class
and calls `register` on a context where `config(block)` throws `StateError` and
`workspaceRoot()` returns `null`, and where the host is unavailable. A module's
`register` must therefore be declarative and config-independent: it may read
configuration later, inside a tool handler, but not while it registers. The
manifest can only describe what a static `register` declares. Only
configuration, the workspace root and host calls are structurally refused
during recording; every other piece of ambient state (`Platform.environment`,
the current directory, the clock, files, FFI, static mutable state) is the
author's responsibility.

`--key-id` is required as soon as the distribution has a `load: runtime` entry.
The id is part of the signed payload, and `build-module` validates it against
`<config>/trust.yaml`: an unknown or expired key, or a private key that does not
match the named key, fails the build (exit 5). `--install` is opt-in: after
every module built and verified, the build copies the signed pairs into
`<data>/extensions`; without it the data directory is untouched, and the owner
still creates `<config>/extensions/<id>.yaml` to approve the extension.

`dart build cli` stays the primary host. The build ships the whole bundle,
`bundle/bin/<exe>` plus `bundle/lib/libdartaot<exe>.so`, because the launcher
resolves the snapshot from `../lib/` and `bin/` alone silently degrades. The
spike `docs/spikes/m11-step-1-build-cli-aot-host.md` proves that this bundle
hosts an AOT module through `Isolate.spawnUri` on Linux.

## Alternatives

- **Author-declared `provides` only, with no code execution.** Rejected: the
  manifest would be whatever the author wrote, not what the module registers,
  so the two drift silently and the host would publish tools the module does not
  serve. Running `register` under a recording harness makes the manifest a fact
  about the code, and a mismatch with the declaration fails the build.
- **A hand-written sidecar manifest.** Rejected: `sha256`, `key_id`, and
  `signature` must be produced over the compiled bytes. An author-written
  sidecar would either be unsigned (the verifier rejects it) or signed by an
  author key the trust anchor does not name, and it would duplicate the identity
  the declaration already carries.
- **Let `cryptography` (through the signing package) into `runtime/bin`.**
  Rejected: the architecture rule keeps `runtime/bin` on `core` and `cli` with
  no external dependencies, and the signing package owns key handling. The build
  shells out to `tools/signing build-module`, which keeps the crypto and the
  private key out of the build process.
- **`dart compile exe` as the primary host.** Rejected: ADR-0025 already chose
  `dart build cli`, and the spike shows the bundle hosts AOT modules on Linux,
  so switching hosts would trade a proven path for a single-executable
  convenience. `dart compile exe` remains the T11 fallback where
  `dart build cli` is unavailable.

## Consequences

- New authoring rule: a runtime extension exposes `<package>/extension.yaml`
  with `entry`, and `register` must not read configuration or the workspace
  root. A registration that varies by configuration cannot be represented in a
  static manifest.
- Loaded-mode MCP and LSP remain unsupported: they register one tool per server
  from configuration, which a config-independent `register` cannot enumerate.
  They continue to ship built in.
- Only workspace packages can be built as runtime modules today: the build
  generates a module package that path-depends on the extension package and
  records its version from the workspace scan, so a hosted package has no path
  through this build. The `acme_finance` entry in the section 11.7 example is
  illustrative.
- `--key-id` becomes mandatory for every distribution with a runtime entry. The
  old `owner` default is gone, and an unknown id fails the build instead of
  producing an extension the verifier rejects.
- `--install` is opt-in and all-or-nothing; a failed build never installs a
  partial pair, and installing never creates the owner approval file.
- The AOT host is verified on Linux only. macOS and Windows remain a manual
  per-OS gate for both the host build and the module load.
- Tests: `runtime/bin/test/build_smoke_test.dart` covers the generate and
  validate paths on every PR and the full module build behind
  `ALTERIONE_BUILD_COMPILE=1`; `e2e/test/alteri_one_aot_load_e2e_test.dart`
  covers load, tool call, unload, and reload behind `ALTERIONE_AOT_LOAD=1`.

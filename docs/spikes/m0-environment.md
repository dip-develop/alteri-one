# M0 environment spike

Recorded 2026-10-21. Inventory of the local development environment and outcomes
of the M0 spikes that depend on it. Each item maps to a `[VERIFY]` check in
`docs/spec/open-questions.md` (section 25.2) and to the M0 acceptance criteria
in `docs/plan/M0.md`.

## Inventory

| Component | Status | Notes |
|---|---|---|
| llama-server | not installed (stale; see update below) | No `llama-server` binary on PATH or in the filesystem at M0. Found 2026-12-23 at `/usr/local/bin/llama-server` (1.1.0-dev, build 12881). T5 and T6 remain open pending verification. |
| Dart SDK | 3.13.5 | `dart language-server` subcommand available; T17 can proceed in M7. |
| mcp_dart | not cached | Available 2.4.3 on pub.dev; T16 can proceed in M8. Cached fallback: `dart_mcp` 0.5.2. |
| keyring (keyring_core / keyring_native) | not cached | 1.0.0 available on pub.dev. Rust toolchain and Secret Service absent on this host. |
| schemantic / schemantic_builder | cached 1.0.0 | Spike succeeded (see `/tmp/opencode/schemantic_spike`). |
| Hive CE | cached | `Box` and `LazyBox` durability with `flush` verified by spike test. |
| Melos | 8.9.0 cached | Syntax verified; T12 closed. |

## Outcomes

### schemantic (T2) — partially resolved
Spike at `/tmp/opencode/schemantic_spike` passed: annotations (`@Schema`, `@Field`,
`@AnyOf`) generate a working `SchemanticType` and JSON schema on Dart 3.13.5.
Keep `[VERIFY]` for edge cases (nested types, enums, defaults). See
`open-questions.md` Q1.

### Hive durability (T7, T9) — closed
Spike test `extensions/memory_hive/test/spike_hive_durability_test.dart` passed:
`Box` and `LazyBox` survive close/reopen after `flush()`. API names
(`openBox`, `openLazyBox`, `flush`, `close`, `get`) verified. T7 and T9 closed.

### Melos syntax (T12) — closed
Melos 8.9.0 scripts and `melos exec` flags verified; see `open-questions.md` Q2.

### llama-server (T5, T6) — open, environment gap
`llama-server` is not installed on this host, so neither `response_format` with
JSON Schema (T5) nor the complete flag list (T6) could be verified. Mitigation:
`doctor` blocks work until the server is configured; use the flags documented in
`docs/spec/providers.md`. Re-run when a `llama-server` build is available.

Update 2026-12-23: `llama-server` is installed on this host at
`/usr/local/bin/llama-server` (`version: 1.1.0-dev (build 12881, commit
779b413a6)`, built with GNU 16.2.1 for Linux x86_64), found during the #217
release-gate spike; the M0 record above is stale from that date on. A real-model
conformance run against it is recorded in
[`m3-llamapulse-conformance.md`](m3-llamapulse-conformance.md). T5 and T6 remain
open: `response_format` with JSON Schema and the complete tools/web-UI flag list
have not been verified against this build.

### dart language-server (T17) — resolved (M7)
The `dart language-server` subcommand was available on SDK 3.13.5; the M7 spike
(`docs/spikes/m7-lsp.md`) drove it over stdio and verified pull diagnostics and
position encodings. T17 resolved in M7; the fallback (publishDiagnostics and
UTF-16 position encoding) was not needed.

### mcp_dart (T16) — resolved (M8)
`mcp_dart` was not cached in M0 but version 2.4.3 is available on pub.dev; the
M8 spike (`docs/spikes/m8-mcp.md`) verified the client API, HTTP address rules,
and protocol version 2026-07-28. T16 resolved in M8; ADR-0002 was revisited
(no `dart_mcp` fallback needed).

### keyring libraries (T19) — resolved (M5)
`keyring_core` / `keyring_native` 1.0.0 are available on pub.dev, but the Rust
toolchain and Secret Service are absent on this host, so the OS keyring spike
could not run. M5 ships the `0600` key file as the signing-key store
(ADR-0026, `docs/security/signing.md`); the OS keyring stays recorded as
deferred. T19 resolved in M5.

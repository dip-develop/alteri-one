# 17. Security

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 17.1 Threat model

| Threat | Mitigation |
|---|---|
| Prompt injection through web pages, email, or files | untrusted block with a random boundary; `PolicyGate` does not depend on the model; tool output is truncated and labeled |
| Malicious extension | Ed25519 signature and sha256 over the canonical manifest, verified against the trust anchor at `<config>/trust.yaml`; the anchor is a privileged config file, so writing it is equivalent to authorising extension code; owner approval in `extensions/*.yaml`; permissions checked on every call |
| Prompt injection reaching the trust anchor | the anchor lives outside every tool's reach: no tool writes the configuration directory, and the model cannot request a configuration write; a change needs the owner's own file access |
| Forged or unapproved approval decision | `POST /v1/approvals/{id}` requires the `approve` scope; the first answer wins and later ones get `409`; the ask is journalled before the prompt, and a timeout refuses |
| Compromised local LLM server | `base_url` on loopback by default; `doctor` verifies that the server's tools are disabled |
| Another local user or a browser page | loopback binding, token file `0600`, `Host` check, `SameSite=Strict` cookie |
| Secret leakage into logs or context | `${env:}` only; the provider never logs response bodies and errors carry the HTTP status only; secrets never enter the prompt. `RedactingLlm` removes the configured API keys and any `Bearer <token>` fragment from thrown error messages (section 12.2 of `providers.md`, ADR-0051) |
| Memory poisoning | `untrusted` flag on entries; untrusted entries appear only as untrusted fragments |
| Loops and runaway cost | `chainId`, `depth`, per-trigger rate limits, budgets, a daily spending limit; a webhook verifies an HMAC-SHA256 signature over the raw body before it starts a run (implemented, M9) |
| Tampered packages or binaries | lock file verification, signed releases, checksums |
| Remote access to a server | TLS, certificate fingerprint pinning in clients, pairing rate limits, authentication log, refusal to start without TLS (section 18.6) |
| Escalation through subtasks | rights can only narrow when delegated (section 8.2) |
| Hidden state observation | an extension sees only the event projection, never the bloc objects (section 8.11) |
| External LSP and MCP servers | commands only from the owner's configuration, minimal `env_allow` environment resolved host-side, `process:` and `net:` permissions, HTTPS-or-loopback gate, untrusted output (section 28) |
| Spawned child process or HTTP request through a host-call | `process:<id>` / `net:<host>` exact permission on every call, `processSpawn` journalled before start ([AGENTS.md invariant 5](../../AGENTS.md)), `env_allow` resolved from the secret store so no secret enters the extension, handles closed on extension drain/kill (ADR-0033) |

## 17.2 Known limits

- An isolate is not a sandbox: an extension in the same process can see the host's memory. For untrusted code, use a separate process under a separate OS user, with cgroups.
- Extension revocation is offline: the trust anchor is read once at startup and held in memory, so removing a key from `<config>/trust.yaml` (or changing its `status`) takes effect on the next verification after a daemon restart, not on the next verification after the edit. A `not_after` already in the anchor still expires with time at the next verification, without a restart. `key_id` is an owner-assigned label, not a certificate identity, and the `0600` key file stays the signing-key store; the OS keyring is post-MVP ([ADR-0052](../adr/0052-os-keyring-post-mvp.md)).
- `llama-server` with its tool flags enabled can act outside `PolicyGate`. Therefore the server's tools are disabled and checked (section 12.3).
- Data in Hive without encryption can be read by anyone with access to the owner's files. Encryption is enabled for personal memory (section 15.4).
- The local OS user is trusted. Protection against that user is out of scope for the MVP.

## 17.3 Vulnerability disclosure

`SECURITY.md` describes a private reporting channel. Vulnerability reports never go to public issues. The threat model is section 17.1 of this document, expanded in [`docs/security/threat-model.md`](../security/threat-model.md); the signing-key policy is [`docs/security/signing.md`](../security/signing.md) (Ed25519 over canonical JSON, `0600` key file; the OS keyring is post-MVP, [ADR-0052](../adr/0052-os-keyring-post-mvp.md), ADR-0026), with the rotation and revocation procedure in [`docs/security/key-rotation.md`](../security/key-rotation.md).

# Threat model

> Status: current. This document expands section 17 of the
> [specification](../spec/security.md); it does not add or change a decision.

AlteriOne is a personal assistant that runs tools, reads files, talks to
external services, and keeps a journal and memory on the owner's machine.
The model is a source of requests, never an authority: every effect passes the
same policy, capability, approval, and journal path. This document lists what
is protected, who can attack it, where trust changes, and what the MVP does
not protect against.

## Assets

| Asset | Where it lives | Why it matters |
|---|---|---|
| Journal | Hive `steps`, `meta`, and `approvals` boxes | The record of every run, tool call, model call, and approval. It is the source of truth for state and replay. |
| Memory | The `memory_hive` backend | Long-lived personal facts and their provenance. A poisoned entry outlives the run that wrote it. |
| Tokens | The `0600` token file and the client configuration | Bearer tokens and pairing codes grant API access to the daemon. |
| Keys | The `0600` signing key and, later, the keyring/secret store | A signing key authenticates loaded extensions; an encryption key protects memory. |
| Trust anchor | `<config>/trust.yaml` | Names the public keys that may authorise loaded extension code; writing it is equivalent to authorising an extension. |
| Workspace files | The task-mode workspace roots | Read and write access to the owner's code, documents, and configuration. |

## Adversaries

- **Prompt injection.** A web page, email, file, or tool result contains
  instructions aimed at the model. The attacker wants a tool call, a memory
  write, or a leak that the owner did not intend.
- **Malicious extension.** A loaded AOT module, or a compromised extension
  author, tries to call the host API outside its granted permissions or to
  observe state it was not approved for.
- **Compromised external server.** A local or remote LLM, LSP, or MCP server
  returns hostile output, changes its own tool list, or tries to widen its
  configured permissions.
- **Local user.** Another OS user, or a browser page on the same machine,
  reaches the loopback HTTP API or reads the owner's files.

## Trust boundaries

- **Untrusted tool output.** Everything that enters model context from the web,
  email, files, an external server, or a tool result is data, not
  instructions. It is truncated, boundary-wrapped, and labeled as untrusted
  before the model sees it.
- **Extension contracts.** An extension receives no core object. It exchanges
  serializable messages over the host API and sees only the state projection
  for its granted topics; it cannot call into the bloc or the domain.
- **Local HTTP.** The daemon binds loopback by default and checks `Host` and
  bearer token scopes. The local HTTP surface is a trust boundary even though
  it runs on the same machine.
- **Process and network.** A spawned server or an outbound request is a
  separate capability (`process:<id>`, `net:<host>`) checked on every call;
  child processes and sockets are closed when the extension is drained.

## Mitigations

- **PolicyGate.** One component decides whether a tool runs. The model cannot
  call a tool directly, request permission itself, or select an external
  server. Actions are denied by default.
- **Taint labels.** Reading an untrusted source labels the whole run and any
  memory entry it writes. A tainted run cannot make external calls without
  owner confirmation and cannot make destructive calls. Only the owner clears
  a label.
- **Capabilities as values.** A run receives explicit tools, network hosts,
  file-system roots, and memory rights. A subtask receives the intersection;
  rights cannot be expanded from inside.
- **Approval.** A risky action goes through the approval channel, is journalled
  before the owner is asked, and is journalled again with its decision and
  reason. A timeout never grants an approval.
- **Journal before effect.** Every side effect is written to the journal before
  it runs; run state is a projection of the journal. A crash cannot leave an
  unrecorded effect behind.
- **Signing.** A loaded extension is verified against an Ed25519 signature over
  the canonical manifest JSON and the sha256 of its module, using the trust
  anchor at `<config>/trust.yaml`, and then approved by the owner in
  `extensions/*.yaml`. The anchor is a privileged config file: no tool writes
  the config directory, so prompt injection cannot add a key. A module the
  startup scan rejects is never served, and `doctor` reports it with its reason.
  See [`signing.md`](signing.md) and [`key-rotation.md`](key-rotation.md).
- **Approval.** A risky action waits for the owner through the API when no
  other channel is supplied. `POST /v1/approvals/{id}` requires the `approve`
  scope; the first answer wins, and a timeout refuses.

## Known limits

- **No remote mode.** Remote deployment, TLS, certificate pinning, pairing rate
  limits, and `public_hosts` are post-MVP (ADR-0041). Do not rely on the
  remote-mode security controls; they are not implemented.
- **No browser cookie yet.** The web client will receive a `SameSite=Strict`
  cookie when M10 lands; local HTTP today authenticates with the bearer token
  only.
- **Approvals are not encrypted yet.** The `approvals` box is plaintext until
  the OS keyring lands. Memory is encrypted only when the `memory_hive` backend
  is configured with a key; the keyring is deferred and the `0600` file is the
  current fallback for key material on POSIX.
- **Extension revocation is offline.** The trust anchor is read once at startup
  and held in memory, so removing a key from `<config>/trust.yaml` (or changing
  its `status`) takes effect on the next verification after a daemon restart;
  there is no online revocation check. A `not_after` already in the anchor still
  expires with time at the next verification, without a restart. `key_id` is an
  owner-assigned label, not a certificate identity, and the `0600` signing-key
  file remains the T19 fallback until the OS keyring lands.
- **The shell allowlist is not a sandbox.** It rejects shell metacharacters and
  runs only allowlisted argv prefixes after an exact, element-wise match. A
  matching command still runs with risk `destructive`, and the risk downgrade
  to `write` is deferred (ADR-0030, ADR-0039). A command that the allowlist
  matches can still do anything that program can do.
- **Real-server gates remain.** Confirmation against a real `llama-server`, a
  real `dart language-server`, and a real MCP server is manual and before
  release; macOS and Windows are manual gates. The tests use fakes and the
  Linux container.
- **The local OS user is trusted.** An isolate is not a sandbox: an extension
  in the same process can read the host's memory and files. Protection against
  the owner's own OS user is out of scope for the MVP.

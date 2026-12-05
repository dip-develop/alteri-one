# 0041. Remote mode is post-MVP

- Status: Accepted
- Date: 2026-12-05

## Context

ADR-0001 put remote deployment in the MVP and the roadmap carried it as M4b: TLS, certificate fingerprint pinning, `api.public_hosts`, pairing rate limits, and CLI contexts. M4 shipped the local daemon (shelf, token pairing, SSE with replay, CLI commands) but none of the remote pieces. The product is a personal assistant for one owner; remote adds a network-facing security surface without daily-use value that local mode does not already provide.

## Decision

Remote mode is post-MVP. The MVP deployment is local: loopback binding with token pairing on the owner's machine. TLS, certificate fingerprint pinning, `api.public_hosts`, pairing rate limits, and CLI contexts are not implemented and leave the MVP. This supersedes ADR-0001's remote-deployment clause; the rest of ADR-0001 stands.

## Alternatives

- **Build M4b before M5–M10.** Rejected: it delays the extension, `task`, LSP, and MCP work that the owner uses daily, and the remote security pieces (pinning, rate limits) need review that is not on the MVP critical path.
- **Drop remote mode entirely.** Rejected: accessing the daemon from another device or a home server remains a goal after the MVP.
- **Ship reverse-proxy TLS only.** Rejected: the pinning, public-host allowlist, pairing limits, and CLI contexts are the parts that make remote safe, and a proxy alone leaves them open.

## Consequences

- The roadmap marks M4b as post-MVP; product, deployment, and testing describe remote as post-MVP.
- T13 (`shelf_io.serve` with `securityContext`) is deferred with the mode.
- The local mode, its token pairing, and the `mode:` configuration key stay as they are; no code is removed.

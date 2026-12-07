# 23. Testing

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

| Level | What it checks | When |
|---|---|---|
| Unit (domain) | `transition`, `effectiveRisk`, `PolicyGate` with taints and rights, budgets | every PR |
| Architecture test | dependency rules (`tools/arch_check`) | every PR |
| Golden JSON | shape of DTOs and events; unknown fields are accepted | every PR |
| Configuration | valid and invalid samples: extra field, wrong type, unquoted `1.10` | every PR |
| State (`bloc_test`) | transitions of `RunBloc`, `ApprovalsBloc`, `ExtensionsBloc` | every PR |
| State projection | topic snapshot and events for subscribers; queue overflow gives `resync_required` | every PR |
| Provider conformance (fake) | scenarios 1–7 from section 12.4 | every PR |
| Provider conformance (real `llama-server`) | actual model behavior | manual, before a release |
| Recovery | graceful stop leaves a flushed journal and close/reopen verified; a true `kill -9`/restart is deferred (manual) | every PR |
| Shutdown | SIGTERM during a tool call; the Windows IPC stop path (implemented, M9) | every PR |
| Injection | `</untrusted>` in data does not escape the block; an external call after reading an untrusted source requires confirmation | every PR |
| Taint | after reading an untrusted source, the label carries into memory writes and later calls | every PR |
| Rights | a subtask never receives rights beyond its parent's | every PR |
| Loops | a trigger that reacts to its own event stops at `depth` (implemented, M9) | every PR |
| Triggers | cron/interval/Webhook config load, missed-run collapse, HMAC valid/tampered/missing, `max_per_hour`, `/v1/triggers` (implemented, M9) | every PR |
| SSE | replay, deduplication, subscription order | every PR |
| Extension signing and trust | negative paths: missing `key_id`, unknown key, expired key, sha256 mismatch, bad signature; `doctor` reports a rejected module and its reason | every PR |
| Approval transport | a decision resumes a blocked run over `POST /v1/approvals/{id}`; with no client the ask waits the window then refuses | every PR |
| Personal builds | `minimal` builds; the reference extension behaves the same in `built_in` and `runtime` modes | every PR (generate/validate); full compile manually, before a release (no scheduled workflow exists) |
| Extension module build | `<package>/extension.yaml` validation; the recording harness refuses `config` and records tools/observes/memory backend; a declaration/record mismatch fails; `--key-id` is required for a runtime entry and an unknown or revoked key exits 5; `--install` copies only verified pairs and never creates the approval file; a failed build deletes its staged artefacts | every PR (generate/validate); the full module build (`ALTERIONE_BUILD_COMPILE=1`) manually, before a release |
| AOT load e2e | a real daemon loads a signed AOT module over HTTP, calls its tool, unloads it, and loads a `stopped` id again | `ALTERIONE_AOT_LOAD=1`, manually before a release |
| Remote mode (post-MVP, ADR-0041) | TLS, fingerprint pinning, pairing rate limit, refusal to start without TLS | not scheduled (post-MVP) |
| Leaks | 100 load and unload cycles of an extension, RSS measured | planned, not implemented |
| e2e | daemon, client, and extension in `local` mode (remote is post-MVP, ADR-0041) | every PR: `melos run test` runs the whole `e2e` package; real servers manually, before a release (no scheduled workflow exists) |
| LSP | fake server: protocol, cancellation, positions; real `dart language-server` on a small project | fake in PRs, real manually before a release |
| MCP | fake stdio server: risks, schemas, `env_allow`, untrusted output, `list_changed` | every PR |
| Task: paths | `..` and symlinks outside the workspace are rejected | every PR |
| Task: patches | `patch` requires exactly one match; an ambiguous patch is rejected | every PR |
| Task: commands | `shell` runs without `sh -c`; metacharacters in arguments are rejected; shell is disabled unless `shell_allowlist` is configured, and when configured only allowlisted argv prefixes run at the host boundary; the risk-downgrade remains deferred | every PR |
| Task: pause | replaying the transcript gives the same context; pause/resume; a true `kill -9` during a task, then `resume`, is deferred (manual) | every PR |
| Task: subtasks | subtask rights do not exceed the parent's; depth is at most 2 | every PR |
| Task: budget and approval | budget exhaustion; the approval timeout moves to `paused`, never to `allow` | every PR |
| Documentation | `docs_check`: links resolve, forbidden terms are absent, required `AGENTS.md` files exist | every PR |

Tests live next to the code. Golden files are updated only by an explicit command and go through review.

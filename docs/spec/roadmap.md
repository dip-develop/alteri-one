# 24. Roadmap and MVP boundaries

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 24.1 MVP boundaries

The MVP is a personal product the owner uses every day. It includes the `chat`, `task`, and `resident` modes, LSP, MCP, local deployment, and the Flutter client. Remote mode is post-MVP (ADR-0041). See `docs/adr/0001-mvp-scope.md`.

Outside the MVP: public release (website, release pipeline, signing, public documentation), an extension marketplace, vector search over memory, agent-generated UI, and a Windows service.

## 24.2 Milestones

Each milestone ends with a green `dart run melos run ci`, updated documents (if decisions changed), and checked steps in `docs/plan/<milestone>.md`.

| Milestone | Scope | In MVP |
|---|---|---|
| M0 | Skeleton: workspace with globs, Melos 8, `analysis_options.yaml`, `tools/arch_check`, `tools/codegen_check`, `tools/docs_check`, CI. Spikes: schemantic, Hive (`flush`, close/reopen; true `kill -9` deferred, manual), llama-server, Melos syntax, `dart language-server`, `mcp_dart`, keyring libraries | yes |
| M1 | Contracts: `alteri_one_contracts`, `alteri_one_provider_api`, `alteri_one_sdk`, `alteri_one_client`, state projection types, golden tests | yes |
| M2 | Domain and loop: `transition`, `PolicyGate` with taints and rights, journal, `RunBloc`, loop with a fake `LlmPort`, `chat` mode | yes |
| M3 | llama.cpp provider: an HTTP-only OpenAI-compatible client against LlamaPulse's `/v1` (ADR-0019), with probe and conformance. Adapter decision recorded as an ADR | yes |
| M4 | Local mode: shelf, token, pairing, SSE with replay, CLI `status`, `run`, `chat`, `watch`, `doctor`. Daemon on macOS and Linux, and on Windows as a logon task (ADR-0009). Target metrics measured (section 2.8): cold start and idle memory are not measured in the JIT baseline; AOT targets remain open | yes |
| M4b | Remote mode: TLS, certificate fingerprint pinning, pairing rate limit, CLI contexts. Post-MVP (ADR-0041) | no |
| M5 | Extensions: built-in mode, `alterione build` with `minimal` and `official`, loaded AOT extensions with signatures, the reference extension in both modes, `memory_hive` memory backend, `skill.load` skills, state observation (section 8.11) | yes |
| M6 | `task` mode: workspace, `workspace` extension, checkpoints, pause and resume, subtasks, budgets, transcripts, context compaction (wired, ADR-0031; sections 15.6, 15.7, 29) | yes |
| M7 | LSP: JSON-RPC client, lifecycle, tools, `lsp__apply_edit` with checkpoints, e2e with `dart language-server` (section 28.2) | yes |
| M8 | MCP: `mcp_dart`, stdio and Streamable HTTP, `env_allow`, risk mapping, untrusted output, `list_changed` (section 28.3) | yes |
| M9 | Triggers and services: `SchedulerBloc`, webhook, approvals through the API, graceful shutdown, `service install` | yes |
| M10 | Clients: Flutter desktop shell (macOS, Linux, Windows) and the layers from section 20, with mobile lifecycle suspend/resume (ADR-0057). Web and memory panes are deferred to M11 (ADR-0058) | yes |
| M11 | Public release: website on Jaspr, release pipeline, signing, documentation, threat model | no |
| After MVP | vector memory search, extension catalog, MCP resources as context, a Windows service; `bloc_signals` is not used and not planned (domain.md) | no |

## 24.3 Order within the MVP

M1 is needed by everything. M2 is needed by M3–M10. M4 is needed by the clients. M5 is needed by M6–M9: `task`, LSP, and MCP work as extensions. M7 and M8 are independent of each other and can run in parallel after M6.

Spikes for M3 (the llama-server adapter) and M7–M8 (LSP and MCP) run in M0 and at the start of each milestone.

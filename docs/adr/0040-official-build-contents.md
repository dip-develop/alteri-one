# 0040. Official build contents

- Status: Accepted
- Date: 2026-12-05

## Context

ADR-0025 fixed the contents of the two personal builds while M5 shipped them: `minimal` is chat-only, and `official` named the built-in `workspace`, `memory_hive`, and `weather` extensions with `lsp` and `mcp` commented out. LSP (M7) and MCP (M8) have since landed and are enabled in `distributions/official/distribution.yaml`, so the build-contents clause of ADR-0025 no longer describes the repository.

## Decision

`official` ships the built-in extensions `alteri_one_ext_workspace`, `alteri_one_ext_memory_hive`, `alteri_one_ext_weather`, `alteri_one_ext_mcp`, and `alteri_one_ext_lsp`. `minimal` stays chat-only with no extensions. This supersedes ADR-0025's build-contents clause; its code-generation and subprocess decisions stand. Distribution version ranges track the current package versions; M11 still owns release versioning.

## Alternatives

- **Keep `lsp` and `mcp` runtime-loaded only.** Rejected: both are first-party MVP extensions, and the official build should exercise the full built-in path.
- **Keep the contents in ADR-0025 and amend its text.** Rejected: accepted ADR decision text is immutable (ADR README).
- **Ship a larger set now.** Rejected: only the five listed extensions have a built-in entry class; anything else would not compile.

## Consequences

- `distributions/official/distribution.yaml` is the source of truth for the shipped set, and the build smoke test compiles both distributions.
- Every listed extension must keep a `register` entry point and remain compatible with the core.
- Distribution version ranges track the current package versions; M11 owns release versioning, and moving the ranges with the packages is not a decision change.

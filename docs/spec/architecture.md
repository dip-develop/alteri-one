# 4–6. Architecture, versions, dependencies

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 4. Dependency versions

Minimum versions as of the date of writing. Check the current version on pub.dev before adding a dependency.

| Component | Minimum | Notes |
|---|---|---|
| Dart SDK | `^3.14.0` | fixed |
| Dart workspace | globs in `workspace:` | globs since Dart 3.11; lock file is generated and not committed |
| Melos | 8.x | configured in the root `pubspec.yaml`; `melos.yaml` is not used; run via `dart run melos` from the workspace lock |
| bloc | `^9.2.0` | pure Dart. `flutter_bloc` only in the client |
| bloc_concurrency | current | `sequential`, `droppable`, `restartable`, `concurrent` |
| bloc_test | current | state tests; `bloc_test` 10 runs against bloc 9.2 (T14 closed) |
| flutter_bloc | `^9.1.2` | BLoC widgets for `clients/app`; pairs with bloc 9. Forbidden in `runtime/core` |
| get_it | current | service locator behind injectable in `runtime/core` and `clients/app` |
| genkit (Dart) | `^1.0.0` | stable release, announced on dart.dev |
| genkit_openai | `^1.0.0` | not used (ADR-0019): the provider is an HTTP-only `package:http` client |
| genkit_middleware | current | retry, SKILL.md loading, tool approval. Not treated as a security boundary |
| genkit_mcp | current | not used in the MCP path (ADR-0002) |
| genkit_anthropic, genkit_google_genai | current | added when a second provider is needed |
| genkit_shelf | not used | the public API is built on `shelf` directly |
| genkit_a2ui | not used in the MVP | outside the MVP |
| dotprompt | `^2.0.0` | `.prompt` files with JSON Schema in the frontmatter |
| handlebars_dart | through dotprompt | no separate dependency unless custom helpers are needed |
| schemantic | `^1.0.0` | stable release; matches genkit (`genkit: ^1.0.0`); used by `packages/contracts` and `runtime/core`, not by providers |
| hive_ce | current | `Box` and `LazyBox` |
| shelf | current | HTTP and HTTPS through `securityContext` [VERIFY signature] |
| injectable | current | DI in `core` and `app`, environments `dev`, `prod`, `test` |
| build_runner | current | code generation for schemantic, injectable, and the design tokens; ceiling `<2.17.0` due to `injectable_generator` (build 4) |
| yaml | current | configuration parsing and `packages/design/tokens.yaml` |
| http | current | client in `alteri_one_client` and providers |
| args | `^2.7.0` | command-line parsing in `runtime/cli` |
| material_ui | `^1.11.1` | Flutter Material Design library, replacement for the deprecated `package:flutter/material.dart`; in the client and in `packages/design` |
| cryptography | `^2.9.0` | pure-Dart Ed25519 + SHA-256 for extension signing; used by `packages/extension_signing` (and the `tools/signing` CLI through it) |
| mcp_dart | `^2.4.4` | MCP client SDK for `alteri_one_ext_mcp` (ADR-0002, spike T16); stdio and Streamable HTTP transports |

All workspace members resolve together. Version conflicts appear immediately. Keep one schemantic line across the workspace and run `dart pub outdated` after every addition.

## 5. Repository layout

The monorepo is one Dart workspace (shared dependency resolution) plus Melos 8 (scripts, filtering, versions, publishing). Packages are grouped by purpose and by publishing rules, not by technology.

```text
alteri-one/
├── pubspec.yaml                 # workspace root and Melos configuration (melos:, melos.scripts)
├── pubspec.lock                 # generated
├── analysis_options.yaml        # shared lint rules, included by each member
│
├── packages/                    # public pub.dev libraries (semver, changelog)
│   ├── contracts/               alteri_one_contracts        protocol, DTOs, events, ToolSpec, manifest
│   ├── extension_signing/       alteri_one_extension_signing  Ed25519 signing, SHA-256, trust anchor, verification
│   ├── provider_api/            alteri_one_provider_api     LlmPort, ModelProvider, LlmCapabilities
│   ├── sdk/                     alteri_one_sdk              API for extension authors
│   ├── client/                  alteri_one_client           HTTP and SSE client
│   ├── prompts/                 alteri_one_prompts          dotprompt, rendering, input validation
│   ├── design/                  alteri_one_design           tokens.yaml → ThemeExtension and CSS
│   └── testkit/                 alteri_one_testkit          conformance suites for providers and extensions
│
├── providers/                   # public LLM providers
│   └── llama_cpp/               alteri_one_provider_llama_cpp
│
├── extensions/                  # first-party extensions (public, semver)
│   ├── weather/                 alteri_one_ext_weather      reference example for authors
│   ├── workspace/               alteri_one_ext_workspace    task mode: workspace and files
│   ├── lsp/                     alteri_one_ext_lsp          LSP client and code tools (MVP)
│   ├── memory_hive/             alteri_one_ext_memory_hive  memory backend on Hive CE
│   └── mcp/                     alteri_one_ext_mcp          MCP client (MVP)
│
├── runtime/                     # core and CLI (publish_to: none)
│   ├── core/                    alteri_one_core             domain, use cases, state, HTTP server
│   ├── cli/                     alteri_one_cli              commands as a library
│   └── bin/                     alteri_one_bin              alterione entry point, build command
│
├── clients/                     # user applications (publish_to: none)
│   ├── app/                     alteri_one_app              Flutter: desktop, web, mobile
│   └── site/                    alteri_one_site             Jaspr SSR, alteri.one
│
├── e2e/                         # end-to-end tests: daemon, extensions, client (publish_to: none)
│
├── tools/                       # development tools (publish_to: none)
│   ├── arch_check/              dependency rule checks
│   ├── signing/                 signing of loaded extensions (Ed25519)
│   ├── codegen_check/           checks that generated code is up to date
│   ├── docs_check/              documentation links and forbidden terms
│   └── metrics/                 section 2.8 metrics harness
│
├── distributions/               # personal build descriptions (YAML only, not packages)
│   ├── minimal/distribution.yaml     chat only
│   └── official/distribution.yaml    contents of the official binary
│
└── docs/
    ├── adr/                     architecture decision records
    ├── security/                signing (`signing.md`), threat model (`threat-model.md`), key rotation (`key-rotation.md`)
    ├── plan/                    milestone work plans
    └── spec/                    specification by topic
```

Extension authoring and personal builds are described in `docs/spec/extensions.md` sections 11 and 11.7.

### 5.1 Workspace rules

- Workspace members are listed with globs in `workspace:` in the root `pubspec.yaml`. Globs are supported since Dart 3.11.
- Every member sets `resolution: workspace`.
- `clients/site` is not a workspace member (ADR-0061): it resolves standalone with the plain Dart SDK and the shared build image. The root list names `clients/app` instead of `clients/*`.
- `distributions/` is not a workspace member: it contains only YAML. Generated packages go to `build/distributions/<name>/` and are also not members.
- A build's output under `build/distributions/<name>/` is generated: `build/bundle/` (the `dart build cli` launcher in `bin/` and the application snapshot in `lib/`), `modules/<id>/` (one generated package per `load: runtime` extension), and `extensions/<id>.aot` plus `<id>.aot.json` (the signed runtime modules). None of it is a workspace member or committed.
- All members resolve together: version conflicts appear immediately. Built-in extensions must be compatible with the core. Heavy or conflicting dependencies are used in loaded mode (section 11.6) or in a separate build.
- The root `analysis_options.yaml` is included by each member with a relative `include:` path.

### 5.2 Melos configuration

Melos 8 reads its settings from the root `pubspec.yaml`. There is no separate `melos.yaml`. Scripts are declared in `melos.scripts`. Melos is run through the workspace lock via `dart run melos` (no global install). T12 is closed: Melos 8 syntax verified against 8.9.0.

```yaml
# pubspec.yaml (root)
name: alteri_one_workspace
publish_to: none
environment:
  sdk: ^3.14.0
workspace:
  - packages/*
  - providers/*
  - extensions/*
  - runtime/*
  - clients/app
  - e2e
  - tools/*
dev_dependencies:
  melos: ^8.9.0
melos:
  scripts:
    format:
      run: dart format --set-exit-if-changed .
    analyze:
      exec:
        command: dart analyze --fatal-infos
        concurrency: 1
    gen:
      exec:
        command: dart run build_runner build --delete-conflicting-outputs
        concurrency: 1
      packageFilters:
        dependsOn: build_runner
    arch:
      run: dart run tools/arch_check/bin/arch_check.dart
    test:
      exec:
        command: dart test
        concurrency: 4
      packageFilters:
        dirExists: test
        ignore:
          - alteri_one_app
          - alteri_one_design
    test_app:
      exec:
        command: flutter test
      packageFilters:
        scope:
          - alteri_one_app
          - alteri_one_design
    ci:
      dependsOn:
        - format
        - analyze
        - arch
        - test
        - test_app
```

[VERIFY T12 closed: Melos 8 syntax verified against 8.9.0.]

Versions and publishing: `melos version` uses conventional commits for `packages/`, `providers/`, and `extensions/`. Publishing follows the dependency order. Packages with `publish_to: none` are never published.

### 5.3 Code generation

Generated files (`*.g.dart`, `*.schemantic.dart`, `*.config.dart`) are never edited by hand and are committed. `tools/codegen_check` runs generation in CI and fails on any diff.

## 6. Dependency rules

| Package | May depend on | Forbidden |
|---|---|---|
| `packages/contracts` | schemantic, meta | runtime, client, Flutter, `dart:io`, genkit |
| `packages/extension_signing` | contracts, cryptography (`^2.9.0`, pure-Dart Ed25519 + SHA-256), meta | runtime, client, Flutter, `dart:io`, yaml, genkit |
| `packages/provider_api` | contracts, meta | core, genkit, http |
| `packages/sdk` | contracts, meta | core, client, provider_api, genkit |
| `packages/client` | contracts, http | core, Flutter |
| `packages/prompts` | dotprompt | core, Flutter |
| `packages/design` | yaml, build (codegen), material_ui | everything else |
| `packages/testkit` | provider_api, contracts, test | core |
| `providers/*` | provider_api, http | core, sdk, genkit, schemantic |
| `extensions/*` | sdk, contracts, and their own dependencies | core, client, provider_api, genkit, bin |
| `runtime/core` | contracts, extension_signing, provider_api, sdk, prompts, bloc, bloc_concurrency, genkit*, hive_ce, injectable, get_it, shelf, yaml, schemantic | Flutter, client, cli, bin, extensions |
| `runtime/cli` | contracts, client, args | core |
| `runtime/bin` | core, cli | extensions directly (only through a personal build) |
| `clients/app` | contracts, client, design, bloc, flutter_bloc, injectable, get_it, Flutter, material_ui | core |
| `clients/site` | design, jaspr, yaml | everything else |
| `e2e` | any workspace member | — |
| `tools/*` | any dev dependencies | must not become runtime dependencies |
| `tools/signing` | contracts, alteri_one_extension_signing, yaml | must not become a runtime dependency of the shipped product |

The rules for `extensions/*` apply in both loading modes (section 11.6). `tools/arch_check` verifies the dependency rules from each `pubspec.yaml`. The e2e suite builds the reference extension in both modes and compares behavior.

`packages/design` has two entry points: `alteri_one_design.dart` for Flutter (`AlteriOneTokens`, imports `dart:ui`) and `tokens.dart` for pure-Dart consumers (`TokenSpec` and the renderer). `clients/site` and the M11 CSS generator import only `tokens.dart`; the Flutter entry point stays for `clients/app`.

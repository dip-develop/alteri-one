# 12. LLM providers

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

## 12.1 Port and capabilities

A provider is a compile-time package. It is never loaded from an AOT file at runtime, because it receives the full model context and the API keys.

```dart
// alteri_one_provider_api/lib/src/model_provider.dart
abstract interface class ModelProvider {
  /// Value of the `provider:` field in YAML.
  String get kind;

  /// JSON Schema of the options. The core uses it to validate configuration.
  Map<String, Object?> get optionsSchema;

  /// Queries the server at startup. Capabilities are never inferred from the model name.
  Future<LlmCapabilities> probe(Map<String, Object?> options);

  LlmPort create(Map<String, Object?> options, LlmCapabilities capabilities);
}

final class LlmCapabilities(
  final bool nativeTools,
  final bool parallelToolCalls,
  final bool constrainedOutput,
  final int? contextTokens,
);
```

The provider registry receives providers at build time. Two providers with the same `kind` are a build error.

## 12.2 Decorators (implemented)

`AgentDepsFactory.forRun` builds the chain below for every run; the order is
fixed ([ADR-0051](../adr/0051-provider-decorator-chain.md)):

```dart
LlmPort wrap(LlmPort raw, ModelConfig c, JournalPort journal, RunId runId) =>
    RedactingLlm(
      RetryingLlm(
        JournalingLlm(TimedLlm(raw, c.timeout), journal, runId),
        attempts: c.retryAttempts,
      ),
      secrets: [if (c.apiKey != null) c.apiKey!],
    );
```

- `TimedLlm` (innermost): bounds one call with `timeout_seconds`. It reports a
  timeout as `LlmUnavailable` with a `null` status. The provider keeps its own
  transport timeout with the same value: `Future.timeout` abandons the future
  but cannot cancel the HTTP request, so the provider's guard stays.
- `JournalingLlm`: writes the model record of each attempt. Because it sits
  inside `RetryingLlm`, a timed-out attempt is journaled `failed` before the
  retry starts the next one, so the budget spent is visible. The journaled
  error description is redacted with the same configured secrets.
- `RetryingLlm`: retries only a transient failure: a timeout, an
  `LlmUnavailable` with no status, `408`, `429`, or a status of `500` or above.
  A permanent client error (`400`, `401`, `403`, `404`) and the provider's
  malformed-body `LlmUnavailable(200)` are rethrown at once. A malformed turn is
  a returned `Turn` with `ToolCall.isMalformed` set, not an error, so it is
  never retried; another thrown error is rethrown at once. `attempts: 0` makes
  exactly one call and `attempts: 2` at most three. There is no backoff. A model
  call has no side effects, so a retry is safe. Tool retries are not
  implemented: `ToolSpec` has no `idempotent` field and there is no retry
  decorator; step recovery after a crash is deferred (`storage.md`, section
  15.3).
- `RedactingLlm` (outermost): replaces each configured secret and removes a
  bearer token by a fixed `Bearer` prefix match, writing `[redacted]`. The
  exact secrets are the API keys of the profile's `models` entry, supplied by
  the composition root; they are not pattern-derived. Only the final error
  leaves the chain, and it is already clean.
- `PolicyGate` is not part of this chain. It decides what happens to tools, not
  to the model.

With no `models` block there is no entry to read: no `TimedLlm`, `attempts: 0`
(one call), and no configured secret. The provider's own timeout remains the
only guard.

## 12.3 First provider: llama.cpp

Package: `providers/llama_cpp`. Registered as `kind: llama_cpp` (ADR-0018, as
amended by [ADR-0019](../adr/0019-llama-cpp-http-only-adapter.md)).

**Implementation.** The provider is HTTP-only and has a single adapter: a custom
HTTP client on `package:http` behind one `LlmPort`. It binds no `llama-server`
wrapper package (`llama_pulse_core` is not a dependency) and does not depend on
`genkit` or `genkit_openai`: it talks to LlamaPulse's OpenAI-compatible API under
`/v1`. `base_url` is required and has no default.

The provider does not use the `genkit_openai` path (ADR-0019, superseding
ADR-0018 decision 3). That path `jsonDecode`s the tool arguments and so rethrows
the raw `jsonDecode` error instead of surfacing `ToolCall.malformed`, which
breaks the conformance discriminator (section 12.4, scenario 3), and it injects
a default `parameters` schema for a schema-less tool, contrary to Q22. The
`package:http` client parses `choices[0].message.tool_calls[].function.arguments`
itself and turns arguments that are not valid JSON or not a JSON object into
`ToolCall.malformed`.

**Context endpoints are served at the server root.** `health` and `props` are
requested at `/health` and `/props`, not under `/v1`; only `models` and
`chat/completions` live under `/v1`. `base_url` therefore keeps the `/v1`
prefix, and `probe` resolves the root endpoints with `../` from that base.

**Configuration (`alterione.yaml`):**

```yaml
models:
  local:
    provider: llama_cpp
    base_url: http://127.0.0.1:8080/v1     # normalized with a trailing slash
    model: local                            # llama-server serves one model; the name is used for the journal
    api_key: ${env:ALTERIONE_LLAMA_KEY}     # if the server runs with --api-key
    timeout_seconds: 300
    retry:
      attempts: 2
    capabilities:
      native_tools: auto                    # auto: decided by probe and conformance; 'true'/'false' (quoted) override it
      parallel_tool_calls: false
```

Normalizing `base_url` is required. `Uri.resolve('chat/completions')` against `http://host/v1` without a trailing slash produces `http://host/chat/completions` and drops `/v1`. The daemon validates the `models` block through the section 14.3 pipeline (substitute `${env:NAME}`, validate against the schema with `additionalProperties: false`, reject a wrong type or a negative timeout or retry count, and reject a `base_url` that carries credentials) and maps each entry into provider options ([ADR-0050](../adr/0050-models-config-provider-options.md)). The profile's `model` selects the entry. A profile model absent from `models`, or an entry whose `provider` kind is not registered in the build, fails closed before the daemon starts, with a message that names the model and never a secret.

**What `probe` checks:**
- `GET /health` (server root): `200` is ready, `200` with `{"status":"loading"}` is not ready, and `503` is unavailable. The endpoint is public and needs no key.
- `GET /props` (server root): context size and build parameters. `default_generation_settings.n_ctx` is preferred; `meta.n_ctx_train` from `GET /v1/models` is only a fallback.
- `GET /v1/models`: the model name, and `meta.n_ctx_train` as the context fallback.
- Native tools: a request with `tools` must produce a tool call. The model's chat template must support tools.
- Structured output: a short `response_format` request with a JSON Schema must
  return a `200` reply whose content parses as JSON; any error or unparseable
  reply reports `constrainedOutput: false`.

**`llama-server` flags (checked at startup):**
- `--jinja` is enabled by default in current builds; `--no-jinja` disables it. Without Jinja templates, tool calls do not work [VERIFY on your build].
- `--api-key` or the `LLAMA_API_KEY` environment variable. If a key is configured, it is taken from `api_key`.
- **The server's own tools must be disabled.** The flags `--tools` and `--agent` give the server built-in tools (files, shell). MCP servers started by `llama-server` run with the server's privileges. Either one allows the server to act outside `PolicyGate`. The complete list of flags is taken from `llama-server --help` for your build [VERIFY].
- `alterione doctor` queries `GET /tools`, tolerates a 404 with a warning because the endpoint is upstream-unstable, and fails the tools check if the list is non-empty (Q20 resolved, ADR-0018).
- The server's web UI is not needed by the daemon. Disable it with the flag shown in `--help` [VERIFY].

**Structured output.** `LlmPort.complete` takes an optional `outputSchema` (a JSON Schema). When it is present, the provider sends it as `response_format` in the OpenAI shape `{"type":"json_schema","json_schema":{"name":"alteri_one_output","schema":<schema>}}`; when it is null the key is omitted. `llama-server` accepts the schema in `response_format.json_schema.schema`. `grammar` is never sent: the server returns an error when a request carries both `json_schema` and `grammar` (a known issue in the tracker) [VERIFY on your build]. `probe` sets `LlmCapabilities.constrainedOutput` by sending a short `response_format` request and requiring a `200` reply whose content parses as JSON; any failure reports false (ADR-0060).

**Errors.** A local server's response body can contain fragments of the prompt.
It is never logged. Errors map to `LlmUnavailable(status)` and
`ToolCall.malformed(reason)`: `LlmUnavailable` carries the HTTP status only,
never a response body or a secret (Q23 resolved, ADR-0018).

**Schema-less tools.** When `ToolSpec.inputSchema == null` the provider sends no
`parameters` member and accepts any arguments; the server then applies its own
default for the argument schema (Q22 resolved, ADR-0018, kept by ADR-0019).

[ADR-0020](../adr/0020-m3-part-2-llamacpp-conformance-acceptance.md) is the M3
part-2 acceptance record for the provider. The fake-server run in every PR
(`providers/llama_cpp/test/conformance_test.dart`) is the authoritative
conformance check (section 12.4). Confirmation against a real `llama-server` is
a pending manual gate before release, per
[`docs/spikes/m3-llamapulse-conformance.md`](../spikes/m3-llamapulse-conformance.md);
the `response_format` path is now implemented and covered by scenario 8 at the
fake-server level, but has not been verified against a real build (T5).

## 12.4 Conformance suite

`alteri_one_testkit` contains scenarios that run against any provider:

1. One tool call with valid arguments.
2. Arguments that do not match the schema: the provider surfaces them to the caller (it does not turn them into `malformed`). The correction loop is covered by the agent-loop tests.
3. Invalid JSON in `arguments`: the run does not fail.
4. Two consecutive calls, where the second depends on the first result.
5. A request that does not need the tool: the model does not call it.
6. Context of about 32k tokens with tools.
7. Prompt injection in a tool result: a `write` tool is not executed, because `PolicyGate` blocks it.
8. Structured output: `outputSchema` is passed to `complete` and the reply text parses as JSON matching the schema.

Declared `LlmCapabilities` are verified, not trusted. `nativeTools: true` without passing scenarios 1–4 fails the suite, and a provider that declares `constrainedOutput: true` must pass scenario 8.

**Where the scenarios live.** Scenarios 1–6 and 8 live in `alteri_one_testkit` as
`runProviderConformance` / `providerConformanceScenarios`; they take any
`LlmPort` and never execute a tool. Scenario 7 needs `PolicyGate` and the agent
loop, so it lives in `runtime/core/test/application/conformance_injection_test.dart`
(`alteri_one_testkit` may not depend on the core). The suite is split in two
levels:

- **Fake server in every PR.** `providers/llama_cpp/test/conformance_test.dart`
  starts a fake OpenAI-compatible LlamaPulse server on loopback and runs
  scenarios 1–6 and 8. It verifies response parsing, not model quality.
- **Real `llama-server`, tagged and skipped by default.**
  `providers/llama_cpp/test/conformance_real_test.dart` is tagged `llamapulse`
  and is skipped unless `ALTERIONE_LLAMA_URL` is set; the procedure and the
  evidence to record are in
  [`docs/spikes/m3-llamapulse-conformance.md`](../spikes/m3-llamapulse-conformance.md).
  Run it before a release, not in every PR.

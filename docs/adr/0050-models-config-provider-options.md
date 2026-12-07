# 0050. `models.*` is validated configuration for provider options

- Status: Accepted
- Date: 2026-12-07

## Context

`docs/spec/providers.md` section 12.3 defines a `models` block that maps a
profile's `model` id to the provider options (`provider`, `base_url`, `model`,
`api_key`, `timeout_seconds`, `retry.attempts`, and the `capabilities`
overrides). The block was never parsed: `_llmFromProviders` probed and created
the provider with an empty map, so `LlamaCppOptions.fromMap` threw
`base_url is required` and a served daemon could not construct the llama.cpp
provider. Only `doctor` read the first `base_url` directly from the merged map,
bypassing validation. Both spec files recorded the mapping as post-MVP. Issue
#218 records the gap as batch B7a; the owner approved turning `models.*` into
validated configuration on 2026-12-07.

## Decision

- `models` is a validated configuration block, not a free-form map. A new
  schemantic schema (`models_schema.dart`) sets `additionalProperties: false` on
  every object, so an unknown key is rejected with the key named (ADR-0015).
- `${env:NAME}` substitution runs before validation, as in the profile
  pipeline. An unset variable is reported by name; the message never repeats a
  substituted value, and no error or log carries an API key.
- `ModelsConfigLoader` maps each entry to a pure `ModelConfig` value. The
  `provider` selector stays on `ModelConfig`; `ModelConfig.options` is the
  provider option map passed to `probe` and `create` and contains no selector
  key, so the provider's `fromMap` accepts it (its `optionsSchema` describes the
  same shape). A `base_url` carrying credentials is rejected at load time, so it
  cannot reach doctor output or a probe.
- `DaemonConfigLoader`/`Daemon.load` validate the block and expose
  `Map<String, ModelConfig> models`; an absent block is an empty map. The
  schema requires `model` even though `LlamaCppOptions` defaults it to `local`,
  so the journal name is explicit in configuration.
- The composition root resolves `models[profile.model]` and passes that
  entry's options to the provider registered under its `provider` kind. A
  profile model with no entry, or an entry whose provider kind is not in the
  build, fails closed before the daemon starts, with a message naming the model
  and never a secret.
- `doctor` reads the typed `models` value for its `base_url` check instead of
  walking the raw merged layers.
- This replaces the "post-MVP" statements in `docs/spec/prompts-config.md`
  section 14.3 and `docs/spec/providers.md` section 12.3. The provider decorator
  chain (`TimedLlm` / `RetryingLlm` / `RedactingLlm`) remains B7b: retry
  attempts are parsed and validated but still inert.

## Alternatives

- Keep reading the first raw `base_url` and defer the mapping: it leaves the
  served daemon unable to construct a provider, the defect this ADR fixes.
- Pass the raw `models` entry, including `provider`, as the option map: the
  provider's `fromMap` rejects the unknown `provider` key, so the selector must
  be separated from the options.
- Give `base_url` a default: the spec makes it required and the provider
  declares no default, so an absent value must fail closed instead of silently
  pointing at a wrong server.
- Let the provider read the merged daemon config directly: provider packages
  must not import `runtime/*` and API keys stay in the composition root.

## Consequences

- A served daemon with a configured `models` block now probes and constructs
  the provider with the configured options; the `base_url is required` failure
  at startup is gone.
- A profile that names a missing model, or an entry with an unknown provider
  kind, stops `serve` with a configuration exit code and a model-naming message.
- `ModelConfig` is a core domain value, so the schema and loader stay in
  `runtime/core`; no provider public API changes.
- The retry policy is still not applied (B7b); `retry.attempts` only reaches the
  provider options and is inert, as `docs/spec/providers.md` section 12.2 says.

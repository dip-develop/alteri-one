// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// One validated entry of the `models` configuration block
/// (docs/spec/providers.md, section 12.3).
///
/// A pure value: loading and validation happen in the configuration layer, and
/// the provider receives [options] as a plain map, exactly as if a build had
/// constructed it. The provider API never imports the core, so this type stays
/// on the core side of the boundary (AGENTS.md invariant 1).
final class ModelConfig {
  /// Creates the entry.
  const new({
    required this.id,
    required this.provider,
    required this.baseUrl,
    required this.model,
    this.apiKey,
    this.timeout = const Duration(seconds: 300),
    this.retryAttempts = 2,
    this.nativeToolsOverride,
    this.parallelToolCalls = false,
  });

  /// The profile-facing model id, the key under `models`.
  final String id;

  /// The provider kind this entry is served by, for example `llama_cpp`.
  final String provider;

  /// The provider base URL, as configured (the provider normalizes it).
  final String baseUrl;

  /// The served model name, used for the journal.
  final String model;

  /// The API key after `${env:NAME}` substitution, or `null` when unset.
  final String? apiKey;

  /// The per-call timeout.
  final Duration timeout;

  /// The number of retry attempts.
  final int retryAttempts;

  /// The `capabilities.native_tools` override, or `null` for `auto`.
  final bool? nativeToolsOverride;

  /// Whether the model may emit several tool calls in one reply.
  final bool parallelToolCalls;

  /// The provider option subtree passed to `probe` and `create`.
  ///
  /// The `provider` selector is not part of the provider options; the
  /// composition root uses [provider] to pick the provider from the registry.
  /// Only `api_key` is omitted when unset; `timeout_seconds`, `retry`, and
  /// `capabilities` are always emitted with the provider's defaults, so the
  /// map has the same shape as a fully configured entry.
  Map<String, Object?> get options => {
    'base_url': baseUrl,
    'model': model,
    if (apiKey != null) 'api_key': apiKey,
    'timeout_seconds': timeout.inSeconds,
    'retry': {'attempts': retryAttempts},
    'capabilities': {
      'native_tools': switch (nativeToolsOverride) {
        null => 'auto',
        true => 'true',
        false => 'false',
      },
      'parallel_tool_calls': parallelToolCalls,
    },
  };
}

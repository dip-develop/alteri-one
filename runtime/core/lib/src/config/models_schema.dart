// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:schemantic/schemantic.dart';

part 'models_schema.g.dart';

/// The JSON Schema of the `models` configuration block
/// (docs/spec/providers.md, section 12.3).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// `capabilities.native_tools` token stays a string; [ModelsConfigLoader]
/// validates it against `auto` / `true` / `false`, the same split the profile
/// loader uses for its enum-like tokens.
@Schema(additionalProperties: false)
abstract class $ModelsConfig {
  /// The configured models, keyed by the profile's `model` id.
  Map<String, $ModelEntryConfig> get models;
}

/// One entry of the `models` block (docs/spec/providers.md, section 12.3).
@Schema(additionalProperties: false)
abstract class $ModelEntryConfig {
  /// The provider kind the entry is served by, for example `llama_cpp`.
  String get provider;

  /// The provider base URL; the provider normalizes it with a trailing slash.
  @Field(name: 'base_url')
  String get baseUrl;

  /// The served model name, used for the journal.
  String get model;

  /// The API key, usually a `${env:NAME}` reference resolved before validation.
  @Field(name: 'api_key')
  String? get apiKey;

  /// The per-call timeout in seconds.
  @Field(name: 'timeout_seconds')
  int? get timeoutSeconds;

  /// The retry configuration.
  $ModelRetryConfig? get retry;

  /// The capability overrides.
  $ModelCapabilitiesConfig? get capabilities;
}

/// The `retry` block of a model entry (section 12.3).
@Schema(additionalProperties: false)
abstract class $ModelRetryConfig {
  /// The number of retry attempts.
  int? get attempts;
}

/// The `capabilities` block of a model entry (section 12.3).
@Schema(additionalProperties: false)
abstract class $ModelCapabilitiesConfig {
  /// `auto`, `true`, or `false`; `auto` lets the probe decide.
  @Field(name: 'native_tools')
  String? get nativeTools;

  /// Whether the model may emit several tool calls in one reply.
  @Field(name: 'parallel_tool_calls')
  bool? get parallelToolCalls;
}

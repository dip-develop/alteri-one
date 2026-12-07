// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0
//
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: prefer_const_constructors, unnecessary_type_name_in_constructor

part of 'models_schema.dart';

// **************************************************************************
// SchemaGenerator
// **************************************************************************

/// The JSON Schema of the `models` configuration block
/// (docs/spec/providers.md, section 12.3).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// `capabilities.native_tools` token stays a string; [ModelsConfigLoader]
/// validates it against `auto` / `true` / `false`, the same split the profile
/// loader uses for its enum-like tokens.
base class ModelsConfig {
  /// Creates a [ModelsConfig] from a JSON map.
  factory ModelsConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  ModelsConfig._(this._json);

  ModelsConfig({required Map<String, ModelEntryConfig> models}) {
    _json = {'models': models.map((k, v) => MapEntry(k, v.toJson()))};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [ModelsConfig].
  static const SchemanticType<ModelsConfig> $schema =
      _ModelsConfigTypeFactory();

  /// The configured models, keyed by the profile's `model` id.
  Map<String, ModelEntryConfig> get models {
    return (_json['models'] as Map).map<String, ModelEntryConfig>(
      (k, v) => MapEntry(
        k as String,
        ModelEntryConfig.fromJson(v as Map<String, dynamic>),
      ),
    );
  }

  /// The configured models, keyed by the profile's `model` id.
  set models(Map<String, ModelEntryConfig> value) {
    _json['models'] = value.map((k, v) => MapEntry(k, v.toJson()));
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [ModelsConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _ModelsConfigTypeFactory extends SchemanticType<ModelsConfig> {
  const _ModelsConfigTypeFactory();

  @override
  ModelsConfig parse(Object? json) {
    return ModelsConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'ModelsConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'models': <String, Object?>{
          'type': 'object',
          'additionalProperties': <String, Object?>{
            r'$ref': r'#/$defs/ModelEntryConfig',
          },
        },
      },
      'required': ['models'],
      'additionalProperties': false,
    },
    dependencies: [ModelEntryConfig.$schema],
  );
}

/// One entry of the `models` block (docs/spec/providers.md, section 12.3).
base class ModelEntryConfig {
  /// Creates a [ModelEntryConfig] from a JSON map.
  factory ModelEntryConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  ModelEntryConfig._(this._json);

  ModelEntryConfig({
    required String provider,
    required String baseUrl,
    required String model,
    String? apiKey,
    int? timeoutSeconds,
    ModelRetryConfig? retry,
    ModelCapabilitiesConfig? capabilities,
  }) {
    _json = {
      'provider': provider,
      'base_url': baseUrl,
      'model': model,
      'api_key': ?apiKey,
      'timeout_seconds': ?timeoutSeconds,
      'retry': ?retry?.toJson(),
      'capabilities': ?capabilities?.toJson(),
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [ModelEntryConfig].
  static const SchemanticType<ModelEntryConfig> $schema =
      _ModelEntryConfigTypeFactory();

  /// The provider kind the entry is served by, for example `llama_cpp`.
  String get provider {
    return _json['provider'] as String;
  }

  /// The provider kind the entry is served by, for example `llama_cpp`.
  set provider(String value) {
    _json['provider'] = value;
  }

  /// The provider base URL; the provider normalizes it with a trailing slash.
  String get baseUrl {
    return _json['base_url'] as String;
  }

  /// The provider base URL; the provider normalizes it with a trailing slash.
  set baseUrl(String value) {
    _json['base_url'] = value;
  }

  /// The served model name, used for the journal.
  String get model {
    return _json['model'] as String;
  }

  /// The served model name, used for the journal.
  set model(String value) {
    _json['model'] = value;
  }

  /// The API key, usually a `${env:NAME}` reference resolved before validation.
  String? get apiKey {
    return _json['api_key'] as String?;
  }

  /// The API key, usually a `${env:NAME}` reference resolved before validation.
  set apiKey(String? value) {
    if (value == null) {
      _json.remove('api_key');
    } else {
      _json['api_key'] = value;
    }
  }

  /// The per-call timeout in seconds.
  int? get timeoutSeconds {
    return (_json['timeout_seconds'] as num?)?.toInt();
  }

  /// The per-call timeout in seconds.
  set timeoutSeconds(int? value) {
    if (value == null) {
      _json.remove('timeout_seconds');
    } else {
      _json['timeout_seconds'] = value;
    }
  }

  /// The retry configuration.
  ModelRetryConfig? get retry {
    return _json['retry'] == null
        ? null
        : ModelRetryConfig.fromJson(_json['retry'] as Map<String, dynamic>);
  }

  /// The retry configuration.
  set retry(ModelRetryConfig? value) {
    if (value == null) {
      _json.remove('retry');
    } else {
      _json['retry'] = value.toJson();
    }
  }

  /// The capability overrides.
  ModelCapabilitiesConfig? get capabilities {
    return _json['capabilities'] == null
        ? null
        : ModelCapabilitiesConfig.fromJson(
            _json['capabilities'] as Map<String, dynamic>,
          );
  }

  /// The capability overrides.
  set capabilities(ModelCapabilitiesConfig? value) {
    if (value == null) {
      _json.remove('capabilities');
    } else {
      _json['capabilities'] = value.toJson();
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [ModelEntryConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _ModelEntryConfigTypeFactory
    extends SchemanticType<ModelEntryConfig> {
  const _ModelEntryConfigTypeFactory();

  @override
  ModelEntryConfig parse(Object? json) {
    return ModelEntryConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'ModelEntryConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'provider': <String, Object?>{'type': 'string'},
        'base_url': <String, Object?>{'type': 'string'},
        'model': <String, Object?>{'type': 'string'},
        'api_key': <String, Object?>{'type': 'string'},
        'timeout_seconds': <String, Object?>{'type': 'integer'},
        'retry': <String, Object?>{r'$ref': r'#/$defs/ModelRetryConfig'},
        'capabilities': <String, Object?>{
          r'$ref': r'#/$defs/ModelCapabilitiesConfig',
        },
      },
      'required': ['provider', 'base_url', 'model'],
      'additionalProperties': false,
    },
    dependencies: [ModelRetryConfig.$schema, ModelCapabilitiesConfig.$schema],
  );
}

/// The `retry` block of a model entry (section 12.3).
base class ModelRetryConfig {
  /// Creates a [ModelRetryConfig] from a JSON map.
  factory ModelRetryConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  ModelRetryConfig._(this._json);

  ModelRetryConfig({int? attempts}) {
    _json = {'attempts': ?attempts};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [ModelRetryConfig].
  static const SchemanticType<ModelRetryConfig> $schema =
      _ModelRetryConfigTypeFactory();

  /// The number of retry attempts.
  int? get attempts {
    return (_json['attempts'] as num?)?.toInt();
  }

  /// The number of retry attempts.
  set attempts(int? value) {
    if (value == null) {
      _json.remove('attempts');
    } else {
      _json['attempts'] = value;
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [ModelRetryConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _ModelRetryConfigTypeFactory
    extends SchemanticType<ModelRetryConfig> {
  const _ModelRetryConfigTypeFactory();

  @override
  ModelRetryConfig parse(Object? json) {
    return ModelRetryConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'ModelRetryConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'attempts': <String, Object?>{'type': 'integer'},
      },
      'additionalProperties': false,
    },
    dependencies: [],
  );
}

/// The `capabilities` block of a model entry (section 12.3).
base class ModelCapabilitiesConfig {
  /// Creates a [ModelCapabilitiesConfig] from a JSON map.
  factory ModelCapabilitiesConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  ModelCapabilitiesConfig._(this._json);

  ModelCapabilitiesConfig({String? nativeTools, bool? parallelToolCalls}) {
    _json = {
      'native_tools': ?nativeTools,
      'parallel_tool_calls': ?parallelToolCalls,
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [ModelCapabilitiesConfig].
  static const SchemanticType<ModelCapabilitiesConfig> $schema =
      _ModelCapabilitiesConfigTypeFactory();

  /// `auto`, `true`, or `false`; `auto` lets the probe decide.
  String? get nativeTools {
    return _json['native_tools'] as String?;
  }

  /// `auto`, `true`, or `false`; `auto` lets the probe decide.
  set nativeTools(String? value) {
    if (value == null) {
      _json.remove('native_tools');
    } else {
      _json['native_tools'] = value;
    }
  }

  /// Whether the model may emit several tool calls in one reply.
  bool? get parallelToolCalls {
    return _json['parallel_tool_calls'] as bool?;
  }

  /// Whether the model may emit several tool calls in one reply.
  set parallelToolCalls(bool? value) {
    if (value == null) {
      _json.remove('parallel_tool_calls');
    } else {
      _json['parallel_tool_calls'] = value;
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [ModelCapabilitiesConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _ModelCapabilitiesConfigTypeFactory
    extends SchemanticType<ModelCapabilitiesConfig> {
  const _ModelCapabilitiesConfigTypeFactory();

  @override
  ModelCapabilitiesConfig parse(Object? json) {
    return ModelCapabilitiesConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'ModelCapabilitiesConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'native_tools': <String, Object?>{'type': 'string'},
        'parallel_tool_calls': <String, Object?>{'type': 'boolean'},
      },
      'additionalProperties': false,
    },
    dependencies: [],
  );
}

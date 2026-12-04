// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0
//
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: prefer_const_constructors, unnecessary_type_name_in_constructor

part of 'trigger_schema.dart';

// **************************************************************************
// SchemaGenerator
// **************************************************************************

/// The JSON Schema of a `triggers/*.yaml` file
/// (docs/spec/prompts-config.md, section 14.1; docs/spikes/m9-triggers-services.md).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// schedule source (`cron`/`interval`/`webhook`) stays plain data; the loader
/// enforces that exactly one is present and validates the `cron` expression,
/// the same split the profile loader uses.
base class TriggerConfig {
  /// Creates a [TriggerConfig] from a JSON map.
  factory TriggerConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  TriggerConfig._(this._json);

  TriggerConfig({required List<TriggerFile> triggers}) {
    _json = {'triggers': triggers.map((e) => e.toJson()).toList()};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [TriggerConfig].
  static const SchemanticType<TriggerConfig> $schema =
      _TriggerConfigTypeFactory();

  /// The triggers declared in the file, each with its own `id`.
  List<TriggerFile> get triggers {
    return (_json['triggers'] as List)
        .map((e) => TriggerFile.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// The triggers declared in the file, each with its own `id`.
  set triggers(List<TriggerFile> value) {
    _json['triggers'] = value.map((e) => e.toJson()).toList();
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [TriggerConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _TriggerConfigTypeFactory extends SchemanticType<TriggerConfig> {
  const _TriggerConfigTypeFactory();

  @override
  TriggerConfig parse(Object? json) {
    return TriggerConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'TriggerConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'triggers': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{r'$ref': r'#/$defs/TriggerFile'},
        },
      },
      'required': ['triggers'],
      'additionalProperties': false,
    },
    dependencies: [TriggerFile.$schema],
  );
}

/// One trigger entry of a `triggers/*.yaml` file (section 14.1).
base class TriggerFile {
  /// Creates a [TriggerFile] from a JSON map.
  factory TriggerFile.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  TriggerFile._(this._json);

  TriggerFile({
    required String id,
    required String profile,
    String? cron,
    String? interval,
    String? mode,
    WebhookConfig? webhook,
    int? maxPerHour,
    bool? enabled,
  }) {
    _json = {
      'id': id,
      'profile': profile,
      'cron': ?cron,
      'interval': ?interval,
      'mode': ?mode,
      'webhook': ?webhook?.toJson(),
      'max_per_hour': ?maxPerHour,
      'enabled': ?enabled,
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [TriggerFile].
  static const SchemanticType<TriggerFile> $schema = _TriggerFileTypeFactory();

  /// The stable trigger id, the key of the `trig:{id}` persistence entry.
  String get id {
    return _json['id'] as String;
  }

  /// The stable trigger id, the key of the `trig:{id}` persistence entry.
  set id(String value) {
    _json['id'] = value;
  }

  /// The profile the trigger starts a run in.
  String get profile {
    return _json['profile'] as String;
  }

  /// The profile the trigger starts a run in.
  set profile(String value) {
    _json['profile'] = value;
  }

  /// The cron expression, for example `0 9 * * *`.
  String? get cron {
    return _json['cron'] as String?;
  }

  /// The cron expression, for example `0 9 * * *`.
  set cron(String? value) {
    if (value == null) {
      _json.remove('cron');
    } else {
      _json['cron'] = value;
    }
  }

  /// The interval token, for example `15m`.
  String? get interval {
    return _json['interval'] as String?;
  }

  /// The interval token, for example `15m`.
  set interval(String? value) {
    if (value == null) {
      _json.remove('interval');
    } else {
      _json['interval'] = value;
    }
  }

  /// The run mode the trigger fires in (`chat`/`task`/`resident`); defaults to
  /// `resident` when absent.
  String? get mode {
    return _json['mode'] as String?;
  }

  /// The run mode the trigger fires in (`chat`/`task`/`resident`); defaults to
  /// `resident` when absent.
  set mode(String? value) {
    if (value == null) {
      _json.remove('mode');
    } else {
      _json['mode'] = value;
    }
  }

  /// The webhook configuration; the trigger fires on a signed HTTP request.
  WebhookConfig? get webhook {
    return _json['webhook'] == null
        ? null
        : WebhookConfig.fromJson(_json['webhook'] as Map<String, dynamic>);
  }

  /// The webhook configuration; the trigger fires on a signed HTTP request.
  set webhook(WebhookConfig? value) {
    if (value == null) {
      _json.remove('webhook');
    } else {
      _json['webhook'] = value.toJson();
    }
  }

  /// The per-trigger rate limit, in fires per hour.
  int? get maxPerHour {
    return (_json['max_per_hour'] as num?)?.toInt();
  }

  /// The per-trigger rate limit, in fires per hour.
  set maxPerHour(int? value) {
    if (value == null) {
      _json.remove('max_per_hour');
    } else {
      _json['max_per_hour'] = value;
    }
  }

  /// Whether the trigger is active; defaults to `true` when absent.
  bool? get enabled {
    return _json['enabled'] as bool?;
  }

  /// Whether the trigger is active; defaults to `true` when absent.
  set enabled(bool? value) {
    if (value == null) {
      _json.remove('enabled');
    } else {
      _json['enabled'] = value;
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [TriggerFile] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _TriggerFileTypeFactory extends SchemanticType<TriggerFile> {
  const _TriggerFileTypeFactory();

  @override
  TriggerFile parse(Object? json) {
    return TriggerFile._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'TriggerFile',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'id': <String, Object?>{'type': 'string'},
        'profile': <String, Object?>{'type': 'string'},
        'cron': <String, Object?>{'type': 'string'},
        'interval': <String, Object?>{'type': 'string'},
        'mode': <String, Object?>{'type': 'string'},
        'webhook': <String, Object?>{r'$ref': r'#/$defs/WebhookConfig'},
        'max_per_hour': <String, Object?>{'type': 'integer'},
        'enabled': <String, Object?>{'type': 'boolean', 'default': true},
      },
      'required': ['id', 'profile'],
      'additionalProperties': false,
    },
    dependencies: [WebhookConfig.$schema],
  );
}

/// The `webhook` block of a trigger (section 14.1).
base class WebhookConfig {
  /// Creates a [WebhookConfig] from a JSON map.
  factory WebhookConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  WebhookConfig._(this._json);

  WebhookConfig({required String secret}) {
    _json = {'secret': secret};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [WebhookConfig].
  static const SchemanticType<WebhookConfig> $schema =
      _WebhookConfigTypeFactory();

  /// The HMAC secret reference (`${env:NAME}`), resolved host-side at load.
  String get secret {
    return _json['secret'] as String;
  }

  /// The HMAC secret reference (`${env:NAME}`), resolved host-side at load.
  set secret(String value) {
    _json['secret'] = value;
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [WebhookConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _WebhookConfigTypeFactory extends SchemanticType<WebhookConfig> {
  const _WebhookConfigTypeFactory();

  @override
  WebhookConfig parse(Object? json) {
    return WebhookConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'WebhookConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'secret': <String, Object?>{'type': 'string'},
      },
      'required': ['secret'],
      'additionalProperties': false,
    },
    dependencies: [],
  );
}

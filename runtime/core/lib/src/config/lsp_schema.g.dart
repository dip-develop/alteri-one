// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0
//
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: prefer_const_constructors, unnecessary_type_name_in_constructor

part of 'lsp_schema.dart';

// **************************************************************************
// SchemaGenerator
// **************************************************************************

/// The JSON Schema of the `lsp` configuration block
/// (docs/spec/integrations-lsp-mcp.md, section 28.2).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// `start` and `idle_shutdown` tokens stay plain strings; the daemon config
/// validates them semantically, the same split the profile loader uses.
base class LspConfig {
  /// Creates a [LspConfig] from a JSON map.
  factory LspConfig.fromJson(Map<String, dynamic> json) => $schema.parse(json);

  LspConfig._(this._json);

  LspConfig({required Map<String, LspServerConfig> servers}) {
    _json = {'servers': servers.map((k, v) => MapEntry(k, v.toJson()))};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [LspConfig].
  static const SchemanticType<LspConfig> $schema = _LspConfigTypeFactory();

  /// The language servers, keyed by server id, for example `dart`.
  Map<String, LspServerConfig> get servers {
    return (_json['servers'] as Map).map<String, LspServerConfig>(
      (k, v) => MapEntry(
        k as String,
        LspServerConfig.fromJson(v as Map<String, dynamic>),
      ),
    );
  }

  /// The language servers, keyed by server id, for example `dart`.
  set servers(Map<String, LspServerConfig> value) {
    _json['servers'] = value.map((k, v) => MapEntry(k, v.toJson()));
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [LspConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _LspConfigTypeFactory extends SchemanticType<LspConfig> {
  const _LspConfigTypeFactory();

  @override
  LspConfig parse(Object? json) {
    return LspConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'LspConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'servers': <String, Object?>{
          'type': 'object',
          'additionalProperties': <String, Object?>{
            r'$ref': r'#/$defs/LspServerConfig',
          },
        },
      },
      'required': ['servers'],
      'additionalProperties': false,
    },
    dependencies: [LspServerConfig.$schema],
  );
}

/// One language server entry of the `lsp.servers` block (section 28.2).
base class LspServerConfig {
  /// Creates a [LspServerConfig] from a JSON map.
  factory LspServerConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  LspServerConfig._(this._json);

  LspServerConfig({
    required List<String> command,
    List<String>? languages,
    List<String>? rootMarkers,
    List<String>? permissions,
    List<String>? envAllow,
    String? start,
    String? idleShutdown,
  }) {
    _json = {
      'command': command,
      'languages': ?languages,
      'root_markers': ?rootMarkers,
      'permissions': ?permissions,
      'env_allow': ?envAllow,
      'start': ?start,
      'idle_shutdown': ?idleShutdown,
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [LspServerConfig].
  static const SchemanticType<LspServerConfig> $schema =
      _LspServerConfigTypeFactory();

  /// The command and arguments that start the server as a single argv list, for
  /// example `[dart, language-server]`. Required: the model must never supply
  /// the command.
  List<String> get command {
    return (_json['command'] as List).cast<String>();
  }

  /// The command and arguments that start the server as a single argv list, for
  /// example `[dart, language-server]`. Required: the model must never supply
  /// the command.
  set command(List<String> value) {
    _json['command'] = value;
  }

  /// The language identifiers this server handles, for example `[dart]`.
  List<String>? get languages {
    return (_json['languages'] as List?)?.cast<String>();
  }

  /// The language identifiers this server handles, for example `[dart]`.
  set languages(List<String>? value) {
    if (value == null) {
      _json.remove('languages');
    } else {
      _json['languages'] = value;
    }
  }

  /// Files that mark a directory as a project root, for example
  /// `[pubspec.yaml]`.
  List<String>? get rootMarkers {
    return (_json['root_markers'] as List?)?.cast<String>();
  }

  /// Files that mark a directory as a project root, for example
  /// `[pubspec.yaml]`.
  set rootMarkers(List<String>? value) {
    if (value == null) {
      _json.remove('root_markers');
    } else {
      _json['root_markers'] = value;
    }
  }

  /// The permissions the server needs, for example `process:dart`.
  List<String>? get permissions {
    return (_json['permissions'] as List?)?.cast<String>();
  }

  /// The permissions the server needs, for example `process:dart`.
  set permissions(List<String>? value) {
    if (value == null) {
      _json.remove('permissions');
    } else {
      _json['permissions'] = value;
    }
  }

  /// The environment variables the server process may read.
  List<String>? get envAllow {
    return (_json['env_allow'] as List?)?.cast<String>();
  }

  /// The environment variables the server process may read.
  set envAllow(List<String>? value) {
    if (value == null) {
      _json.remove('env_allow');
    } else {
      _json['env_allow'] = value;
    }
  }

  /// How the server starts, for example `on_demand`.
  String? get start {
    return _json['start'] as String?;
  }

  /// How the server starts, for example `on_demand`.
  set start(String? value) {
    if (value == null) {
      _json.remove('start');
    } else {
      _json['start'] = value;
    }
  }

  /// How long the server stays idle before it is shut down, for example `10m`.
  String? get idleShutdown {
    return _json['idle_shutdown'] as String?;
  }

  /// How long the server stays idle before it is shut down, for example `10m`.
  set idleShutdown(String? value) {
    if (value == null) {
      _json.remove('idle_shutdown');
    } else {
      _json['idle_shutdown'] = value;
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [LspServerConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _LspServerConfigTypeFactory extends SchemanticType<LspServerConfig> {
  const _LspServerConfigTypeFactory();

  @override
  LspServerConfig parse(Object? json) {
    return LspServerConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'LspServerConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'command': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'languages': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'root_markers': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'permissions': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'env_allow': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'start': <String, Object?>{'type': 'string'},
        'idle_shutdown': <String, Object?>{'type': 'string'},
      },
      'required': ['command'],
      'additionalProperties': false,
    },
    dependencies: [],
  );
}

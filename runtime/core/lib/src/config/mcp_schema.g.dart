// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0
//
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: prefer_const_constructors, unnecessary_type_name_in_constructor

part of 'mcp_schema.dart';

// **************************************************************************
// SchemaGenerator
// **************************************************************************

/// The JSON Schema of the `mcp` configuration block
/// (docs/spec/integrations-lsp-mcp.md, section 28.3).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The risk
/// tokens in [McpToolsConfig] stay plain strings; the daemon config validates
/// them semantically against `Risk`, the same split the profile loader uses.
base class McpConfig {
  /// Creates a [McpConfig] from a JSON map.
  factory McpConfig.fromJson(Map<String, dynamic> json) => $schema.parse(json);

  McpConfig._(this._json);

  McpConfig({required Map<String, McpServerConfig> servers}) {
    _json = {'servers': servers.map((k, v) => MapEntry(k, v.toJson()))};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [McpConfig].
  static const SchemanticType<McpConfig> $schema = _McpConfigTypeFactory();

  /// The MCP servers, keyed by server id, for example `issues`.
  Map<String, McpServerConfig> get servers {
    return (_json['servers'] as Map).map<String, McpServerConfig>(
      (k, v) => MapEntry(
        k as String,
        McpServerConfig.fromJson(v as Map<String, dynamic>),
      ),
    );
  }

  /// The MCP servers, keyed by server id, for example `issues`.
  set servers(Map<String, McpServerConfig> value) {
    _json['servers'] = value.map((k, v) => MapEntry(k, v.toJson()));
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [McpConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _McpConfigTypeFactory extends SchemanticType<McpConfig> {
  const _McpConfigTypeFactory();

  @override
  McpConfig parse(Object? json) {
    return McpConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'McpConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'servers': <String, Object?>{
          'type': 'object',
          'additionalProperties': <String, Object?>{
            r'$ref': r'#/$defs/McpServerConfig',
          },
        },
      },
      'required': ['servers'],
      'additionalProperties': false,
    },
    dependencies: [McpServerConfig.$schema],
  );
}

/// One MCP server entry of the `mcp.servers` block (section 28.3).
base class McpServerConfig {
  /// Creates a [McpServerConfig] from a JSON map.
  factory McpServerConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  McpServerConfig._(this._json);

  McpServerConfig({
    required String transport,
    List<String>? command,
    List<String>? args,
    String? url,
    List<String>? permissions,
    List<String>? envAllow,
    int? maxOutputBytes,
    McpToolsConfig? tools,
  }) {
    _json = {
      'transport': transport,
      'command': ?command,
      'args': ?args,
      'url': ?url,
      'permissions': ?permissions,
      'env_allow': ?envAllow,
      'max_output_bytes': ?maxOutputBytes,
      'tools': ?tools?.toJson(),
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [McpServerConfig].
  static const SchemanticType<McpServerConfig> $schema =
      _McpServerConfigTypeFactory();

  /// The transport: `stdio` or `http` (streamable HTTP).
  String get transport {
    return _json['transport'] as String;
  }

  /// The transport: `stdio` or `http` (streamable HTTP).
  set transport(String value) {
    _json['transport'] = value;
  }

  /// The executable and its arguments as a single argv list for the `stdio`
  /// transport, for example `[example-mcp-server, --stdio]`.
  List<String>? get command {
    return (_json['command'] as List?)?.cast<String>();
  }

  /// The executable and its arguments as a single argv list for the `stdio`
  /// transport, for example `[example-mcp-server, --stdio]`.
  set command(List<String>? value) {
    if (value == null) {
      _json.remove('command');
    } else {
      _json['command'] = value;
    }
  }

  /// Additional arguments appended to [command] for the `stdio` transport.
  List<String>? get args {
    return (_json['args'] as List?)?.cast<String>();
  }

  /// Additional arguments appended to [command] for the `stdio` transport.
  set args(List<String>? value) {
    if (value == null) {
      _json.remove('args');
    } else {
      _json['args'] = value;
    }
  }

  /// The endpoint for the streamable HTTP transport.
  String? get url {
    return _json['url'] as String?;
  }

  /// The endpoint for the streamable HTTP transport.
  set url(String? value) {
    if (value == null) {
      _json.remove('url');
    } else {
      _json['url'] = value;
    }
  }

  /// The permissions the server needs, for example `process:example-mcp-server`.
  List<String>? get permissions {
    return (_json['permissions'] as List?)?.cast<String>();
  }

  /// The permissions the server needs, for example `process:example-mcp-server`.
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

  /// The maximum size in bytes of a text result block before truncation.
  int? get maxOutputBytes {
    return (_json['max_output_bytes'] as num?)?.toInt();
  }

  /// The maximum size in bytes of a text result block before truncation.
  set maxOutputBytes(int? value) {
    if (value == null) {
      _json.remove('max_output_bytes');
    } else {
      _json['max_output_bytes'] = value;
    }
  }

  /// The per-tool risk configuration.
  McpToolsConfig? get tools {
    return _json['tools'] == null
        ? null
        : McpToolsConfig.fromJson(_json['tools'] as Map<String, dynamic>);
  }

  /// The per-tool risk configuration.
  set tools(McpToolsConfig? value) {
    if (value == null) {
      _json.remove('tools');
    } else {
      _json['tools'] = value.toJson();
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [McpServerConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _McpServerConfigTypeFactory extends SchemanticType<McpServerConfig> {
  const _McpServerConfigTypeFactory();

  @override
  McpServerConfig parse(Object? json) {
    return McpServerConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'McpServerConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'transport': <String, Object?>{'type': 'string'},
        'command': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'args': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'url': <String, Object?>{'type': 'string'},
        'permissions': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'env_allow': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'max_output_bytes': <String, Object?>{'type': 'integer'},
        'tools': <String, Object?>{r'$ref': r'#/$defs/McpToolsConfig'},
      },
      'required': ['transport'],
      'additionalProperties': false,
    },
    dependencies: [McpToolsConfig.$schema],
  );
}

/// The `tools` block of an MCP server (section 28.3).
base class McpToolsConfig {
  /// Creates a [McpToolsConfig] from a JSON map.
  factory McpToolsConfig.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  McpToolsConfig._(this._json);

  McpToolsConfig({String? defaultRisk, Map<String, String>? overrides}) {
    _json = {'default_risk': ?defaultRisk, 'overrides': ?overrides};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [McpToolsConfig].
  static const SchemanticType<McpToolsConfig> $schema =
      _McpToolsConfigTypeFactory();

  /// The risk applied to a tool without an override, for example `external`.
  String? get defaultRisk {
    return _json['default_risk'] as String?;
  }

  /// The risk applied to a tool without an override, for example `external`.
  set defaultRisk(String? value) {
    if (value == null) {
      _json.remove('default_risk');
    } else {
      _json['default_risk'] = value;
    }
  }

  /// Per-tool risk overrides, keyed by the server-side tool name.
  Map<String, String>? get overrides {
    return (_json['overrides'] as Map?)?.cast<String, String>();
  }

  /// Per-tool risk overrides, keyed by the server-side tool name.
  set overrides(Map<String, String>? value) {
    if (value == null) {
      _json.remove('overrides');
    } else {
      _json['overrides'] = value;
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [McpToolsConfig] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _McpToolsConfigTypeFactory extends SchemanticType<McpToolsConfig> {
  const _McpToolsConfigTypeFactory();

  @override
  McpToolsConfig parse(Object? json) {
    return McpToolsConfig._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'McpToolsConfig',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'default_risk': <String, Object?>{'type': 'string'},
        'overrides': <String, Object?>{
          'type': 'object',
          'additionalProperties': <String, Object?>{'type': 'string'},
        },
      },
      'additionalProperties': false,
    },
    dependencies: [],
  );
}

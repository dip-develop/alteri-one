// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0
//
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: prefer_const_constructors, unnecessary_type_name_in_constructor

part of 'extension_declaration_schema.dart';

// **************************************************************************
// SchemaGenerator
// **************************************************************************

/// The JSON Schema of an extension declaration `extension.yaml`
/// (docs/spec/extensions.md, section 11.7).
///
/// The declaration is the static half of an extension's identity: the build and
/// the runtime both read it, so it is validated with the same pipeline as a
/// `distribution.yaml`. `additionalProperties: false` on every object rejects
/// an unknown key. The build records the runtime-provided contents separately;
/// the declaration carries no `observes`.
base class ExtensionDeclaration {
  /// Creates a [ExtensionDeclaration] from a JSON map.
  factory ExtensionDeclaration.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  ExtensionDeclaration._(this._json);

  ExtensionDeclaration({
    required String id,
    required String entry,
    required List<String> permissions,
    ExtensionDeclarationProvides? provides,
  }) {
    _json = {
      'id': id,
      'entry': entry,
      'permissions': permissions,
      'provides': ?provides?.toJson(),
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [ExtensionDeclaration].
  static const SchemanticType<ExtensionDeclaration> $schema =
      _ExtensionDeclarationTypeFactory();

  /// The extension id, for example `weather`.
  String get id {
    return _json['id'] as String;
  }

  /// The extension id, for example `weather`.
  set id(String value) {
    _json['id'] = value;
  }

  /// The class name the build and runtime call, for example
  /// `WeatherExtension`.
  String get entry {
    return _json['entry'] as String;
  }

  /// The class name the build and runtime call, for example
  /// `WeatherExtension`.
  set entry(String value) {
    _json['entry'] = value;
  }

  /// The permission strings the extension asks the owner to approve. Empty
  /// when the extension calls no host API.
  List<String> get permissions {
    return (_json['permissions'] as List).cast<String>();
  }

  /// The permission strings the extension asks the owner to approve. Empty
  /// when the extension calls no host API.
  set permissions(List<String> value) {
    _json['permissions'] = value;
  }

  /// What the extension statically registers. Optional: the recording harness
  /// is otherwise the only source.
  ExtensionDeclarationProvides? get provides {
    return _json['provides'] == null
        ? null
        : ExtensionDeclarationProvides.fromJson(
            _json['provides'] as Map<String, dynamic>,
          );
  }

  /// What the extension statically registers. Optional: the recording harness
  /// is otherwise the only source.
  set provides(ExtensionDeclarationProvides? value) {
    if (value == null) {
      _json.remove('provides');
    } else {
      _json['provides'] = value.toJson();
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [ExtensionDeclaration] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _ExtensionDeclarationTypeFactory
    extends SchemanticType<ExtensionDeclaration> {
  const _ExtensionDeclarationTypeFactory();

  @override
  ExtensionDeclaration parse(Object? json) {
    return ExtensionDeclaration._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'ExtensionDeclaration',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'id': <String, Object?>{'type': 'string'},
        'entry': <String, Object?>{'type': 'string'},
        'permissions': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'provides': <String, Object?>{
          r'$ref': r'#/$defs/ExtensionDeclarationProvides',
        },
      },
      'required': ['id', 'entry', 'permissions'],
      'additionalProperties': false,
    },
    dependencies: [ExtensionDeclarationProvides.$schema],
  );
}

/// The static contents an extension registers (section 11.7).
base class ExtensionDeclarationProvides {
  /// Creates a [ExtensionDeclarationProvides] from a JSON map.
  factory ExtensionDeclarationProvides.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  ExtensionDeclarationProvides._(this._json);

  ExtensionDeclarationProvides({
    List<String>? tools,
    List<String>? triggers,
    List<String>? channels,
    List<String>? context,
    bool? memoryBackend,
    List<String>? skills,
  }) {
    _json = {
      'tools': ?tools,
      'triggers': ?triggers,
      'channels': ?channels,
      'context': ?context,
      'memory_backend': ?memoryBackend,
      'skills': ?skills,
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [ExtensionDeclarationProvides].
  static const SchemanticType<ExtensionDeclarationProvides> $schema =
      _ExtensionDeclarationProvidesTypeFactory();

  /// Tool names without the `{extId}__` prefix.
  List<String>? get tools {
    return (_json['tools'] as List?)?.cast<String>();
  }

  /// Tool names without the `{extId}__` prefix.
  set tools(List<String>? value) {
    if (value == null) {
      _json.remove('tools');
    } else {
      _json['tools'] = value;
    }
  }

  /// Trigger ids the extension registers.
  List<String>? get triggers {
    return (_json['triggers'] as List?)?.cast<String>();
  }

  /// Trigger ids the extension registers.
  set triggers(List<String>? value) {
    if (value == null) {
      _json.remove('triggers');
    } else {
      _json['triggers'] = value;
    }
  }

  /// Channel ids the extension registers.
  List<String>? get channels {
    return (_json['channels'] as List?)?.cast<String>();
  }

  /// Channel ids the extension registers.
  set channels(List<String>? value) {
    if (value == null) {
      _json.remove('channels');
    } else {
      _json['channels'] = value;
    }
  }

  /// Context provider ids the extension registers.
  List<String>? get context {
    return (_json['context'] as List?)?.cast<String>();
  }

  /// Context provider ids the extension registers.
  set context(List<String>? value) {
    if (value == null) {
      _json.remove('context');
    } else {
      _json['context'] = value;
    }
  }

  /// Whether the extension is a memory backend.
  bool? get memoryBackend {
    return _json['memory_backend'] as bool?;
  }

  /// Whether the extension is a memory backend.
  set memoryBackend(bool? value) {
    if (value == null) {
      _json.remove('memory_backend');
    } else {
      _json['memory_backend'] = value;
    }
  }

  /// Skill names the extension ships.
  List<String>? get skills {
    return (_json['skills'] as List?)?.cast<String>();
  }

  /// Skill names the extension ships.
  set skills(List<String>? value) {
    if (value == null) {
      _json.remove('skills');
    } else {
      _json['skills'] = value;
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [ExtensionDeclarationProvides] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _ExtensionDeclarationProvidesTypeFactory
    extends SchemanticType<ExtensionDeclarationProvides> {
  const _ExtensionDeclarationProvidesTypeFactory();

  @override
  ExtensionDeclarationProvides parse(Object? json) {
    return ExtensionDeclarationProvides._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'ExtensionDeclarationProvides',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'tools': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'triggers': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'channels': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'context': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
        'memory_backend': <String, Object?>{'type': 'boolean'},
        'skills': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{'type': 'string'},
        },
      },
      'additionalProperties': false,
    },
    dependencies: [],
  );
}

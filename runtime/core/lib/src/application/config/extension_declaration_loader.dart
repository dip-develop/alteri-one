// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Loads and validates an extension declaration `extension.yaml`
/// (docs/spec/extensions.md, section 11.7).
///
/// The loader is file-free: it takes the YAML text and returns the parsed
/// [ExtensionDeclaration]. It runs the same pipeline as the distribution
/// loader: parse the YAML, validate the shape against the schemantic schema
/// (which rejects an unknown key through `additionalProperties: false`), then
/// check the id, the entry class name, and every permission against the
/// grammar the host API enforces. A malformed file raises [BuildException].
library;

import 'package:yaml/yaml.dart';

import '../../config/extension_declaration_schema.dart';
import 'distribution_loader.dart';

/// Matches a valid extension id: lowercase, starts with a letter, at most 32
/// characters.
final RegExp _idPattern = RegExp(r'^[a-z][a-z0-9_]{0,31}$');

/// Matches a valid entry point: a Dart class name.
final RegExp _entryPattern = RegExp(r'^[A-Z][A-Za-z0-9_]*$');

/// Matches the model-facing tool-name shape: `{extId}__{name}` over
/// `[a-z0-9_]`, up to 48 characters (docs/spec/extensions.md, section 11.5).
final RegExp _llmNamePattern = RegExp(r'^[a-z0-9_]{1,48}$');

/// The host API permissions with no argument, checked as exact strings by
/// `HostApi` (host_api.dart).
const Set<String> _exactPermissions = {
  'host.memory.read',
  'host.memory.write',
  'host.shell',
  'host.artifact.write',
};

/// The host API permission prefixes that take a non-empty argument
/// (`net:<host>`, `host.fs:<root>`, `host.secret:<name>`, `process:<id>`).
const List<String> _prefixedPermissions = [
  'net:',
  'host.fs:',
  'host.secret:',
  'process:',
];

/// Whether [name] is a tool name the model may see
/// (docs/spec/extensions.md, section 11.5): `[a-z0-9_]`, 1–48 characters.
///
/// Shared so the host (`ExtensionsBloc`) and the build (`validateModuleSet`)
/// reject the same names instead of keeping a copy each.
bool isValidLlmName(String name) => _llmNamePattern.hasMatch(name);

/// Loads an [ExtensionDeclaration] from [yamlText].
///
/// Throws [BuildException] when the text is not a YAML mapping, fails schema
/// validation (a missing required field, a wrong type, or an unknown key), or
/// carries an id, entry, or permission the host refuses.
Future<ExtensionDeclaration> loadExtensionDeclaration(String yamlText) async {
  final Object? document = _loadYaml(yamlText);
  if (document is! Map<Object?, Object?>) {
    throw const BuildException(
      'invalid extension.yaml: must be a YAML mapping',
    );
  }
  final Map<String, Object?> json = _plain(document);

  final errors = await ExtensionDeclaration.$schema.validate(json);
  if (errors.isNotEmpty) {
    throw BuildException(
      'invalid extension.yaml: '
      '${errors.map((error) => error.toErrorString()).join('; ')}',
    );
  }

  final ExtensionDeclaration declaration = ExtensionDeclaration.fromJson(json);
  if (!_idPattern.hasMatch(declaration.id)) {
    throw BuildException(
      'invalid extension.yaml: field "id" must match '
      '$_idPattern, got "${declaration.id}"',
    );
  }
  if (!_entryPattern.hasMatch(declaration.entry)) {
    throw BuildException(
      'invalid extension.yaml: field "entry" must be a Dart class name '
      'matching $_entryPattern, got "${declaration.entry}"',
    );
  }
  for (final String permission in declaration.permissions) {
    if (!isHostPermission(permission)) {
      throw BuildException(
        'invalid extension.yaml: field "permissions" entry "$permission" '
        'is not a permission the host API checks; expected one of '
        '${_exactPermissions.join(', ')} or a non-empty argument after one of '
        '${_prefixedPermissions.join(', ')}',
      );
    }
  }
  return declaration;
}

/// Whether [permission] is a string the host API can check.
///
/// Derived from `HostApi` (host_api.dart): the exact grants `host.memory.read`,
/// `host.memory.write`, `host.shell`, and `host.artifact.write`, plus a
/// non-empty argument after `net:`, `host.fs:`, `host.secret:`, or `process:`.
/// Shared so the build (`validateModuleSet`) checks the same grammar.
bool isHostPermission(String permission) {
  if (_exactPermissions.contains(permission)) return true;
  for (final String prefix in _prefixedPermissions) {
    if (permission.startsWith(prefix) && permission.length > prefix.length) {
      return true;
    }
  }
  return false;
}

Object? _loadYaml(String yamlText) {
  try {
    return loadYaml(yamlText);
  } on YamlException catch (error) {
    throw BuildException('invalid extension.yaml: ${error.message}');
  }
}

Map<String, Object?> _plain(Map<Object?, Object?> document) => {
  for (final MapEntry(:key, :value) in document.entries)
    key.toString(): _normalize(value),
};

Object? _normalize(Object? value) {
  switch (value) {
    case Map<Object?, Object?>():
      return _plain(value);
    case List<Object?>():
      return [for (final element in value) _normalize(element)];
    default:
      return value;
  }
}

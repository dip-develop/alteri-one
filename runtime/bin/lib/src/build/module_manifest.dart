// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Builds and cross-checks the sidecar manifest of a runtime extension
/// (docs/spec/extensions.md, section 11.7; docs/security/signing.md).
///
/// The manifest is assembled from two sources: the static `extension.yaml`
/// declaration (id, permissions, and optional `provides`) and the JSON record
/// the module's `tool/record.dart` prints (tools, observes, memory backend).
/// [moduleManifest] merges them into the unsigned payload; `tools/signing`
/// adds `sha256`, `key_id`, and `signature`. [validateModuleSet] checks the
/// whole distribution's runtime entries before anything is compiled, so a
/// duplicate id or a tool name the host would reject fails the build instead
/// of producing an unloadable module.
library;

import 'dart:convert';

import 'package:alteri_one_core/alteri_one_core.dart';

/// One tool a module recorded while it registered.
typedef RecordedTool = ({String name, String llmName});

/// The JSON record a module's `tool/record.dart` prints.
final class ModuleRecord {
  /// Creates a record from already-parsed parts.
  const new({
    required this.tools,
    required this.observes,
    required this.memoryBackend,
  });

  /// Parses the single JSON line the recording harness prints.
  ///
  /// Throws [BuildException] when the text is not JSON, is not an object, or
  /// does not carry the shape `{tools: [{name, llmName}], observes: [String],
  /// memoryBackend: bool}`. A bad shape means the harness or the extension
  /// link is broken, so the build must not sign a half-read manifest.
  factory parse(String json) {
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException catch (error) {
      throw BuildException(
        'extension record is not valid JSON: ${error.message}',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw const BuildException(
        'extension record must be a JSON object with "tools", "observes" and '
        '"memoryBackend"',
      );
    }

    final Object? rawTools = decoded['tools'];
    if (rawTools is! List<Object?>) {
      throw const BuildException(
        'extension record field "tools" must be a list',
      );
    }
    final tools = <RecordedTool>[];
    for (final Object? rawTool in rawTools) {
      if (rawTool is! Map<String, Object?>) {
        throw const BuildException(
          'extension record field "tools" must hold objects with "name" and '
          '"llmName"',
        );
      }
      final Object? name = rawTool['name'];
      final Object? llmName = rawTool['llmName'];
      if (name is! String || name.isEmpty) {
        throw const BuildException(
          'extension record tool has no non-empty "name"',
        );
      }
      if (llmName is! String || llmName.isEmpty) {
        throw BuildException(
          'extension record tool "$name" has no non-empty "llmName"',
        );
      }
      tools.add((name: name, llmName: llmName));
    }

    final Object? rawObserves = decoded['observes'];
    if (rawObserves is! List<Object?> ||
        rawObserves.any((value) => value is! String)) {
      throw const BuildException(
        'extension record field "observes" must be a list of strings',
      );
    }

    final Object? memoryBackend = decoded['memoryBackend'];
    if (memoryBackend is! bool) {
      throw const BuildException(
        'extension record field "memoryBackend" must be a bool',
      );
    }

    return ModuleRecord(
      tools: List<RecordedTool>.unmodifiable(tools),
      observes: List<String>.unmodifiable(rawObserves.cast<String>()),
      memoryBackend: memoryBackend,
    );
  }

  /// The tools `register` declared, in registration order.
  final List<RecordedTool> tools;

  /// The `StateTopic` names `register` observed, in registration order.
  final List<String> observes;

  /// Whether `register` called `provideMemoryBackend`.
  final bool memoryBackend;
}

/// One runtime extension of the distribution, as declared and as recorded.
final class ModuleEntry {
  /// Creates the entry from its static [declaration] and its [recorded] run.
  const new({required this.declaration, required this.recorded});

  /// The validated `extension.yaml` declaration.
  final ExtensionDeclaration declaration;

  /// What the module's recording harness printed.
  final ModuleRecord recorded;
}

/// The unsigned sidecar manifest for [declaration] and [recorded].
///
/// [version] is the extension package version, [contract] the built-against
/// `alteri_one_contracts` version, [sdk] the exact Dart SDK version, and
/// [target] the platform triple. The signer adds `sha256`, `key_id`, and
/// `signature` afterwards; this map must not carry them.
///
/// `provides.tools` and `provides.memory_backend` come from the record (they
/// are only knowable at runtime); `triggers`, `channels`, `context`, and
/// `skills` come from the static declaration when it supplies them and are
/// empty otherwise. `observes` comes from the record only.
Map<String, Object?> moduleManifest({
  required ExtensionDeclaration declaration,
  required String version,
  required String contract,
  required ModuleRecord recorded,
  required String sdk,
  required String target,
}) {
  final ExtensionDeclarationProvides? provides = declaration.provides;
  return <String, Object?>{
    'id': declaration.id,
    'version': version,
    'contract': contract,
    'sdk': sdk,
    'target': target,
    'provides': <String, Object?>{
      'tools': <String>[
        for (final RecordedTool tool in recorded.tools) tool.name,
      ],
      'triggers': List<String>.of(provides?.triggers ?? const <String>[]),
      'channels': List<String>.of(provides?.channels ?? const <String>[]),
      'context': List<String>.of(provides?.context ?? const <String>[]),
      'memory_backend': recorded.memoryBackend,
      'skills': List<String>.of(provides?.skills ?? const <String>[]),
    },
    'permissions': List<String>.of(declaration.permissions),
    'observes': List<String>.of(recorded.observes),
  };
}

/// Validates every runtime extension [entries] after recording and before any
/// module is compiled.
///
/// Rejects, with [BuildException]:
/// - an id used by more than one runtime entry;
/// - a recorded `llmName` that is not `'{id}__{name}'`;
/// - a derived tool name outside `^[a-z0-9_]{1,48}$`;
/// - a permission the host API grammar does not accept;
/// - a static `provides.tools` that differs from the recorded tool set, or a
///   static `provides.memory_backend` that differs from the record.
void validateModuleSet(List<ModuleEntry> entries) {
  final Set<String> ids = <String>{};
  for (final ModuleEntry entry in entries) {
    final ExtensionDeclaration declaration = entry.declaration;
    final String id = declaration.id;
    if (!ids.add(id)) {
      throw BuildException(
        'duplicate extension id "$id" in the distribution: every runtime '
        'module must have a unique id',
      );
    }
    _validateTools(id, entry.recorded);
    _validatePermissions(id, declaration);
    _validateStaticTools(id, declaration.provides, entry.recorded);
    _validateStaticMemoryBackend(id, declaration.provides, entry.recorded);
  }
}

void _validateTools(String id, ModuleRecord recorded) {
  for (final RecordedTool tool in recorded.tools) {
    final String expected = '${id}__${tool.name}';
    if (tool.llmName != expected) {
      throw BuildException(
        'tool "${tool.name}" of extension "$id" recorded llmName '
        '"${tool.llmName}", expected "$expected"',
      );
    }
    if (!isValidLlmName(tool.llmName)) {
      throw BuildException(
        'tool name "${tool.llmName}" of extension "$id" does not match '
        '^[a-z0-9_]{1,48}\$ (the host rejects it): shorten the id or the tool '
        'name to at most 48 characters over [a-z0-9_]',
      );
    }
  }
}

void _validatePermissions(String id, ExtensionDeclaration declaration) {
  for (final String permission in declaration.permissions) {
    if (!isHostPermission(permission)) {
      throw BuildException(
        'extension "$id" asks for permission "$permission", which the host '
        'API does not check (docs/spec/extensions.md, section 11.4)',
      );
    }
  }
}

void _validateStaticTools(
  String id,
  ExtensionDeclarationProvides? provides,
  ModuleRecord recorded,
) {
  final List<String>? declared = provides?.tools;
  if (declared == null) return;
  final Set<String> declaredSet = declared.toSet();
  final Set<String> recordedSet = {
    for (final RecordedTool tool in recorded.tools) tool.name,
  };
  if (declaredSet.length != recordedSet.length ||
      !declaredSet.containsAll(recordedSet)) {
    throw BuildException(
      'extension "$id" declares provides.tools ${_sorted(declaredSet)} in '
      'extension.yaml but its register records ${_sorted(recordedSet)}; the '
      'two must match',
    );
  }
}

void _validateStaticMemoryBackend(
  String id,
  ExtensionDeclarationProvides? provides,
  ModuleRecord recorded,
) {
  final bool? declared = provides?.memoryBackend;
  if (declared == null || declared == recorded.memoryBackend) return;
  throw BuildException(
    'extension "$id" declares provides.memory_backend $declared in '
    'extension.yaml but its register records ${recorded.memoryBackend}',
  );
}

List<String> _sorted(Set<String> values) => values.toList()..sort();

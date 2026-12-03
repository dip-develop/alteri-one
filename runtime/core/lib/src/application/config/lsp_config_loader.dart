// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Loads and validates the `lsp` configuration block
/// (docs/spec/integrations-lsp-mcp.md, section 28.2).
///
/// The loader is file-free: it takes the already-merged `lsp` block (a plain
/// `Map<String, Object?>`) and returns the parsed [LspServerSpec] list. It runs
/// the section 14.3 pipeline: validate the shape against the schemantic schema
/// (which rejects an unknown key through `additionalProperties: false`), then
/// the semantic checks — `command` must be non-empty, `permissions` must
/// contain a `process:<id>` entry, `start` must be `on_demand`, `idle_shutdown`
/// must look like `10m`, and every `env_allow` name must be backed by a
/// `host.secret:<NAME>` permission. A malformed block raises
/// [ConfigurationException].
///
/// No `${env:...}` substitution happens here (section 14.3 step 2 is the
/// profile's concern); `env_allow` names are preserved literally so the host
/// resolves them from the secret store at spawn time (ADR-0033).
library;

import '../../config/lsp_schema.dart';
import 'configuration_exception.dart';

/// One validated language server entry of the `lsp.servers` block
/// (section 28.2).
///
/// A pure value: the loader copies the lists into unmodifiable views, so a
/// caller cannot change a spec by mutating what it passed in. The core never
/// imports `extensions/lsp` (AGENTS.md invariant 1); this type is the
/// serializable hand-off the host delivers to the extension.
final class LspServerSpec {
  /// Creates the spec.
  ///
  /// Copies [command], [languages], [rootMarkers], [permissions], and
  /// [envAllow] into unmodifiable lists.
  new({
    required this.id,
    required List<String> command,
    required List<String> languages,
    required List<String> rootMarkers,
    required List<String> permissions,
    required List<String> envAllow,
    this.start,
    this.idleShutdown,
  }) : command = List.unmodifiable(command),
       languages = List.unmodifiable(languages),
       rootMarkers = List.unmodifiable(rootMarkers),
       permissions = List.unmodifiable(permissions),
       envAllow = List.unmodifiable(envAllow);

  /// The server id, the key under `lsp.servers`, for example `dart`.
  final String id;

  /// The command and arguments that start the server as a single argv list, for
  /// example `[dart, language-server]`.
  final List<String> command;

  /// The language identifiers this server handles, for example `[dart]`.
  final List<String> languages;

  /// Files that mark a directory as a project root, for example
  /// `[pubspec.yaml]`.
  final List<String> rootMarkers;

  /// The permissions the server needs, for example `process:dart`.
  final List<String> permissions;

  /// The environment variables the server process may read, preserved
  /// literally (no `${env:...}` substitution at parse time).
  final List<String> envAllow;

  /// How the server starts, or `null` when unset (the extension defaults to
  /// `on_demand`).
  final String? start;

  /// How long the server stays idle before it is shut down, as the raw token
  /// (for example `10m`), or `null` to keep it running until the daemon stops.
  final String? idleShutdown;
}

/// Loads a list of [LspServerSpec] from the `lsp` block (section 28.2).
final class LspConfigLoader {
  /// Creates the loader.
  const new();

  /// Parses [lspBlock] (the value under the `lsp` key of `alterione.yaml`) into
  /// one [LspServerSpec] per configured server.
  ///
  /// Throws [ConfigurationException] when the block fails schema validation (a
  /// wrong type, a missing required field, or an unknown key), names a server
  /// without a `command`, omits the `process:<id>` permission, sets a `start`
  /// other than `on_demand`, sets an `idle_shutdown` that is not a `<n><unit>`
  /// token, or lists an `env_allow` name without a matching
  /// `host.secret:<NAME>` permission.
  Future<List<LspServerSpec>> load(Map<String, Object?> lspBlock) async {
    final Map<String, Object?> json = _deepPlain(lspBlock);

    final errors = await LspConfig.$schema.validate(json);
    if (errors.isNotEmpty) {
      throw ConfigurationException(
        'invalid lsp block: '
        '${errors.map((error) => error.toErrorString()).join('; ')}',
      );
    }

    final LspConfig config = LspConfig.fromJson(json);
    final specs = <LspServerSpec>[];
    for (final MapEntry(key: id, value: server) in config.servers.entries) {
      specs.add(_map(id, server));
    }
    return specs;
  }

  LspServerSpec _map(String id, LspServerConfig server) {
    final command = server.command;
    if (command.isEmpty) {
      throw ConfigurationException('lsp server "$id" has an empty "command"');
    }

    final permissions = server.permissions ?? const <String>[];
    final hasProcess = permissions.any(
      (permission) => permission == 'process:$id',
    );
    if (!hasProcess) {
      throw ConfigurationException(
        'lsp server "$id" has no "process:$id" permission',
      );
    }

    final start = server.start;
    if (start != null && start != 'on_demand') {
      throw ConfigurationException(
        'lsp server "$id" has unknown start "$start"; expected "on_demand"',
      );
    }

    final idleShutdown = server.idleShutdown;
    if (idleShutdown != null && !_durationPattern.hasMatch(idleShutdown)) {
      throw ConfigurationException(
        'lsp server "$id" has invalid idle_shutdown "$idleShutdown"; '
        'expected a token like "10m"',
      );
    }

    final envAllow = server.envAllow ?? const <String>[];
    final secretGrants = <String>{
      for (final permission in permissions)
        if (permission.startsWith('host.secret:'))
          permission.substring('host.secret:'.length),
    };
    for (final name in envAllow) {
      if (!secretGrants.contains(name)) {
        throw ConfigurationException(
          'lsp server "$id" lists env_allow "$name" with no matching '
          '"host.secret:$name" permission',
        );
      }
    }

    return LspServerSpec(
      id: id,
      command: command,
      languages: server.languages ?? const <String>[],
      rootMarkers: server.rootMarkers ?? const <String>[],
      permissions: permissions,
      envAllow: envAllow,
      start: start,
      idleShutdown: idleShutdown,
    );
  }

  Map<String, Object?> _deepPlain(Map<Object?, Object?> document) => {
    for (final MapEntry(:key, :value) in document.entries)
      key.toString(): _deepValue(value),
  };

  Object? _deepValue(Object? value) {
    if (value is Map) {
      return _deepPlain(value);
    }
    if (value is List) {
      return [for (final Object? item in value) _deepValue(item)];
    }
    return value;
  }
}

final RegExp _durationPattern = RegExp(r'^(\d+)([smhd])$');

/// Serializes [specs] into the `lsp` configuration block JSON map
/// (`{'servers': {id: {...}}}`) the daemon injects into the built-in context
/// and the loaded-extension transport (M7 Step 7; Option B).
///
/// The result is a plain JSON map derived from the core-owned [LspServerSpec]
/// list; the core never imports `extensions/lsp` (AGENTS.md invariant 1), so
/// this is the serializable hand-off the daemon delivers as the `lsp` block
/// (`ExtensionContext.config('lsp')`). The shape mirrors the `lsp` block schema
/// (`lsp_schema.dart`): `command`, `languages`, `root_markers`, `permissions`,
/// `env_allow`, `start`, and `idle_shutdown`.
Map<String, Object?> lspBlockFromSpecs(List<LspServerSpec> specs) => {
  'servers': {
    for (final LspServerSpec spec in specs) spec.id: _serverJson(spec),
  },
};

Map<String, Object?> _serverJson(LspServerSpec spec) => {
  'command': spec.command,
  'languages': spec.languages,
  'root_markers': spec.rootMarkers,
  'permissions': spec.permissions,
  'env_allow': spec.envAllow,
  'start': ?spec.start,
  'idle_shutdown': ?spec.idleShutdown,
};

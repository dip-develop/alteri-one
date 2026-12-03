// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

/// How the lifecycle starts a language server
/// (docs/spec/integrations-lsp-mcp.md §28.2).
enum LspStartMode {
  /// Start on the first request in a workspace.
  onDemand,
}

/// Per-server configuration for `alteri_one_ext_lsp`
/// (docs/spec/integrations-lsp-mcp.md §28.2).
///
/// The owner sets this in the `lsp.servers` block; the model can neither choose
/// a server nor change its command, arguments, or environment. The extension
/// receives an immutable list of these at construction (built-in mode) or
/// through the host configuration channel (loaded mode, M7 Step 7).
final class LspServerConfig {
  /// Creates a server configuration.
  const new({
    required this.id,
    required this.command,
    this.languages = const [],
    this.rootMarkers = const [],
    this.permissions = const [],
    this.envAllow = const [],
    this.start = LspStartMode.onDemand,
    this.idleShutdown,
  });

  /// The server identifier, for example `dart`.
  final String id;

  /// The command and arguments that start the server, for example
  /// `[dart, language-server]`.
  final List<String> command;

  /// The language identifiers this server handles, for example `[dart]`.
  final List<String> languages;

  /// Files that mark a directory as a project root, for example
  /// `[pubspec.yaml]`.
  final List<String> rootMarkers;

  /// Granted permissions, for example `process:dart`. The host enforces them on
  /// every host-call.
  final List<String> permissions;

  /// The only environment variable names a child receives; each value is
  /// resolved host-side from `${env:...}` and gated by `host.secret:<NAME>`.
  final List<String> envAllow;

  /// How the server is started.
  final LspStartMode start;

  /// How long the server stays idle before it is shut down, or `null` to keep
  /// it running until the daemon stops.
  final Duration? idleShutdown;

  /// The `process:<id>` permission id the host checks for this server's
  /// process host-calls.
  ///
  /// Falls back to the first `process:` permission, then to the server id.
  String get processPermissionId {
    for (final permission in permissions) {
      if (permission == 'process:$id') return id;
    }
    for (final permission in permissions) {
      if (permission.startsWith('process:')) {
        return permission.substring('process:'.length);
      }
    }
    return id;
  }
}

/// Parses the `lsp` configuration block delivered by the host into immutable
/// [LspServerConfig] values (docs/spec/integrations-lsp-mcp.md §28.2; M7 Step
/// 7).
///
/// The block is the validated JSON map the host delivers through
/// `ExtensionContext.config('lsp')`: `{'servers': {id: {...}}}`. A block
/// without a `servers` entry yields an empty list. Unknown keys are rejected
/// (fail-closed) so a typo does not silently disable a setting. A server
/// without a `command` is rejected: the model must never supply the command.
List<LspServerConfig> parseLspServers(Map<String, Object?> block) {
  final servers = block['servers'];
  if (servers == null) return const [];
  if (servers is! Map) {
    throw const FormatException('lsp.servers must be a map');
  }
  final result = <LspServerConfig>[];
  final entries = servers.cast<String, Object?>();
  for (final MapEntry(key: id, value: entry) in entries.entries) {
    result.add(_parseServer(id, entry));
  }
  return result;
}

LspServerConfig _parseServer(String id, Object? value) {
  if (value is! Map) {
    throw FormatException('lsp.servers.$id must be a map');
  }
  final json = value.cast<String, Object?>();
  _rejectUnknown(id, json);
  final command = _stringList(id, 'command', json['command']);
  if (command.isEmpty) {
    throw FormatException('lsp.servers.$id.command must not be empty');
  }
  return LspServerConfig(
    id: id,
    command: command,
    languages: _stringList(id, 'languages', json['languages']),
    rootMarkers: _stringList(id, 'root_markers', json['root_markers']),
    permissions: _stringList(id, 'permissions', json['permissions']),
    envAllow: _stringList(id, 'env_allow', json['env_allow']),
    start: _parseStart(id, json['start']),
    idleShutdown: _parseDuration(id, json['idle_shutdown']),
  );
}

void _rejectUnknown(String id, Map<String, Object?> json) {
  const allowed = {
    'command',
    'languages',
    'root_markers',
    'permissions',
    'env_allow',
    'start',
    'idle_shutdown',
  };
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw FormatException('lsp.servers.$id has unknown key "$key"');
    }
  }
}

List<String> _stringList(String id, String key, Object? value) {
  if (value == null) return const [];
  if (value is! List) {
    throw FormatException('lsp.servers.$id.$key must be a list');
  }
  return value.cast<String>();
}

LspStartMode _parseStart(String id, Object? value) {
  if (value == null) return LspStartMode.onDemand;
  if (value == 'on_demand') return LspStartMode.onDemand;
  throw FormatException(
    'lsp.servers.$id.start must be "on_demand", got "$value"',
  );
}

Duration? _parseDuration(String id, Object? value) {
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('lsp.servers.$id.idle_shutdown must be a string');
  }
  final match = _durationPattern.firstMatch(value);
  if (match == null) {
    throw FormatException(
      'lsp.servers.$id.idle_shutdown must look like "10m", got "$value"',
    );
  }
  final amount = int.parse(match.group(1)!);
  final unit = match.group(2)!;
  final multiplier = switch (unit) {
    's' => 1,
    'm' => 60,
    'h' => 3600,
    'd' => 86400,
    _ => throw FormatException('unknown duration unit "$unit"'),
  };
  return Duration(seconds: amount * multiplier);
}

final RegExp _durationPattern = RegExp(r'^(\d+)([smhd])$');

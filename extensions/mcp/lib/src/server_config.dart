// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

/// How the extension reaches an MCP server (docs/spec/integrations-lsp-mcp.md
/// §28.3).
enum McpTransportKind {
  /// A child process spoken to over newline-delimited JSON-RPC 2.0 on
  /// stdin/stdout.
  stdio,

  /// A Streamable HTTP endpoint.
  http,
}

/// Per-server configuration for `alteri_one_ext_mcp`
/// (docs/spec/integrations-lsp-mcp.md §28.3).
///
/// The owner sets this in the `mcp.servers` block; the model can neither choose
/// a server nor change its command, address, or environment. The extension
/// receives an immutable list of these at construction (built-in mode) or
/// through the host configuration channel (loaded mode, M8 Step 4).
///
/// A stdio server sets [transport] to [McpTransportKind.stdio] with [command]
/// (and optional [args], [envAllow]); an HTTP server sets it to
/// [McpTransportKind.http] with [url].
final class McpServerConfig {
  /// Creates a server configuration.
  const new({
    required this.id,
    this.transport = McpTransportKind.stdio,
    this.command = const [],
    this.args = const [],
    this.url,
    this.envAllow = const [],
    this.maxOutputBytes = ToolSpec.defaultMaxOutputBytes,
    this.permissions = const [],
    this.defaultRisk = Risk.external,
    this.overrides = const {},
    this.protocolVersion,
  });

  /// The server identifier, used in the tool name `mcp__{server}_{tool}`.
  final String id;

  /// The transport kind.
  final McpTransportKind transport;

  /// The command and arguments for a stdio server (empty for HTTP).
  final List<String> command;
  final List<String> args;

  /// The Streamable HTTP endpoint URL (null for stdio).
  final String? url;

  /// The only environment variable names a stdio child receives; each value is
  /// resolved host-side from `${env:...}` and gated by `host.secret:<NAME>`
  /// (docs/spec/integrations-lsp-mcp.md §28.1, ADR-0033).
  final List<String> envAllow;

  /// The maximum number of bytes a text block of a tool result contributes to
  /// the model context; longer text is truncated (section 28.3). Defaults to
  /// [ToolSpec.defaultMaxOutputBytes] when the configuration omits it.
  final int maxOutputBytes;

  /// Granted permissions, for example `process:example` or
  /// `net:api.example.net`. The host enforces them on every host-call.
  final List<String> permissions;

  /// The risk applied to every tool of this server unless overridden.
  final Risk defaultRisk;

  /// Per-tool risk overrides, keyed by the server-side tool name. An override
  /// may raise a risk, never lower it below [defaultRisk]
  /// (docs/spec/integrations-lsp-mcp.md §28.3).
  final Map<String, Risk> overrides;

  /// The preferred MCP protocol version, or `null` for the SDK default
  /// (2026-07-28 with legacy fallback). A server that does not support an
  /// agreed version is rejected at connect (docs/spec/integrations-lsp-mcp.md
  /// §28.3).
  final String? protocolVersion;
}

/// Parses the `mcp` configuration block delivered by the host into immutable
/// [McpServerConfig] values (docs/spec/integrations-lsp-mcp.md §28.3; M8 Step
/// 4).
///
/// The block is the validated JSON map the host delivers through
/// `ExtensionContext.config('mcp')`: `{'servers': {id: {...}}}`. Unknown keys
/// are rejected (fail-closed) so a typo does not silently disable a setting. A
/// stdio server must set a non-empty `command`; an HTTP server must set a
/// `url`. The model can neither choose a server nor change its command,
/// address, or environment.
List<McpServerConfig> parseMcpServers(Map<String, Object?> block) {
  final servers = block['servers'];
  if (servers == null) return const [];
  if (servers is! Map) {
    throw const FormatException('mcp.servers must be a map');
  }
  final result = <McpServerConfig>[];
  final entries = servers.cast<String, Object?>();
  for (final MapEntry(key: id, value: entry) in entries.entries) {
    result.add(_parseServer(id, entry));
  }
  return result;
}

McpServerConfig _parseServer(String id, Object? value) {
  if (value is! Map) {
    throw FormatException('mcp.servers.$id must be a map');
  }
  final json = value.cast<String, Object?>();
  _rejectUnknown(id, json);
  final transport = _parseTransport(id, json['transport']);
  final command = _stringList(id, 'command', json['command']);
  final url = _string(id, 'url', json['url']);
  switch (transport) {
    case McpTransportKind.stdio:
      if (command.isEmpty) {
        throw FormatException('mcp.servers.$id.command must not be empty');
      }
    case McpTransportKind.http:
      if (url == null || url.isEmpty) {
        throw FormatException('mcp.servers.$id.url must not be empty');
      }
  }

  var defaultRisk = Risk.external;
  var overrides = const <String, Risk>{};
  final tools = json['tools'];
  if (tools != null) {
    if (tools is! Map) {
      throw FormatException('mcp.servers.$id.tools must be a map');
    }
    final toolsJson = tools.cast<String, Object?>();
    _rejectUnknownTools(id, toolsJson);
    defaultRisk =
        _riskOrNull(id, 'tools.default_risk', toolsJson['default_risk']) ??
        defaultRisk;
    overrides = _parseOverrides(id, toolsJson['overrides'], defaultRisk);
  }

  return McpServerConfig(
    id: id,
    transport: transport,
    command: command,
    args: _stringList(id, 'args', json['args']),
    url: url,
    envAllow: _stringList(id, 'env_allow', json['env_allow']),
    maxOutputBytes: _int(id, 'max_output_bytes', json['max_output_bytes']),
    permissions: _stringList(id, 'permissions', json['permissions']),
    defaultRisk: defaultRisk,
    overrides: overrides,
  );
}

void _rejectUnknown(String id, Map<String, Object?> json) {
  const allowed = {
    'transport',
    'command',
    'args',
    'url',
    'permissions',
    'env_allow',
    'max_output_bytes',
    'tools',
  };
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw FormatException('mcp.servers.$id has unknown key "$key"');
    }
  }
}

void _rejectUnknownTools(String id, Map<String, Object?> json) {
  const allowed = {'default_risk', 'overrides'};
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw FormatException('mcp.servers.$id.tools has unknown key "$key"');
    }
  }
}

McpTransportKind _parseTransport(String id, Object? value) {
  if (value == 'stdio') return McpTransportKind.stdio;
  if (value == 'http') return McpTransportKind.http;
  throw FormatException(
    'mcp.servers.$id.transport must be "stdio" or "http", got "$value"',
  );
}

List<String> _stringList(String id, String key, Object? value) {
  if (value == null) return const [];
  if (value is! List) {
    throw FormatException('mcp.servers.$id.$key must be a list');
  }
  return value.cast<String>();
}

String? _string(String id, String key, Object? value) {
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('mcp.servers.$id.$key must be a string');
  }
  return value;
}

int _int(String id, String key, Object? value) {
  if (value == null) return ToolSpec.defaultMaxOutputBytes;
  if (value is! int) {
    throw FormatException('mcp.servers.$id.$key must be an integer');
  }
  return value;
}

Risk? _riskOrNull(String id, String key, Object? value) {
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('mcp.servers.$id.$key must be a string');
  }
  for (final risk in Risk.values) {
    if (risk.name == value) return risk;
  }
  throw FormatException('mcp.servers.$id.$key has unknown risk "$value"');
}

Map<String, Risk> _parseOverrides(String id, Object? value, Risk defaultRisk) {
  if (value == null) return const {};
  if (value is! Map) {
    throw FormatException('mcp.servers.$id.tools.overrides must be a map');
  }
  final result = <String, Risk>{};
  final entries = value.cast<String, Object?>();
  for (final MapEntry(key: tool, value: token) in entries.entries) {
    if (token is! String) {
      throw FormatException(
        'mcp.servers.$id.tools.overrides.$tool must be a string',
      );
    }
    final risk = _riskOrNull(id, 'tools.overrides.$tool', token)!;
    if (risk.index < defaultRisk.index) {
      throw FormatException(
        'mcp.servers.$id.tools.overrides.$tool is ${risk.name}, '
        'lower than default_risk ${defaultRisk.name}',
      );
    }
    result[tool] = risk;
  }
  return result;
}

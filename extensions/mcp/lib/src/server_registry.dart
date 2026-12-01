// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'host_http_transport.dart';
import 'host_stdio_transport.dart';
import 'server_config.dart';
import 'tool_name.dart';

// The registry takes named parameters that differ from the private field names,
// so initializing formals cannot be used.
// ignore_for_file: prefer_initializing_formals

/// Raised when an MCP server cannot be loaded: a name collision, an unsupported
/// protocol version, or a transport that failed to start
/// (docs/spec/integrations-lsp-mcp.md §28.3).
final class McpLoadException implements Exception {
  /// Creates the error for [server] with [message].
  const new(this.server, this.message);

  /// The server that failed to load.
  final String server;

  /// The human-readable reason (never a secret).
  final String message;

  @override
  String toString() => 'McpLoadException($server: $message)';
}

/// One connected MCP server: its client, the tool specs it contributed, and a
/// map from canonical tool name to the server-side tool name.
final class _ServerConnection {
  const new({
    required this.config,
    required this.client,
    required this.toolToRemote,
  });

  final McpServerConfig config;
  final McpClient client;
  final Map<String, String> toolToRemote;

  Future<void> close() => client.close();
}

/// Connects the configured MCP servers at extension load, registers their tools
/// on the [ExtensionContext], and routes `tools/call` through the host
/// (docs/spec/integrations-lsp-mcp.md §28.3).
///
/// A name collision between two servers, or a server that does not support an
/// agreed protocol version, is a load error ([McpLoadException]): the whole
/// extension refuses to load rather than silently dropping tools. Server hints
/// (`readOnlyHint`, `destructiveHint`) are advisory only and never lower the
/// configured risk (M8 Step 8 refines the mapping; this type applies
/// [McpServerConfig.defaultRisk] and `overrides`).
final class McpServerRegistry {
  /// Creates a registry that will connect the [servers] through [host].
  new({required HostClient host, required List<McpServerConfig> servers})
    : _host = host,
      _servers = servers;

  final HostClient _host;
  final List<McpServerConfig> _servers;
  final List<_ServerConnection> _connections = <_ServerConnection>[];

  /// Connects every configured server and registers its tools on [ctx].
  ///
  /// Throws [McpLoadException] on the first server that fails to load; the
  /// caller then aborts the extension load.
  Future<void> connectAndRegister(ExtensionContext ctx) async {
    final usedNames = <String, String>{};
    for (final config in _servers) {
      final client = await _connect(config);
      final specs = <ToolSpec>[];
      final toolToRemote = <String, String>{};

      final listed = await client.listTools();
      for (final tool in listed.tools) {
        final canonical = normalizeToolName(config.id, tool.name);
        final previous = usedNames[canonical];
        if (previous != null && previous != '${config.id}/${tool.name}') {
          await client.close().catchError((Object _) {});
          throw McpLoadException(
            config.id,
            'tool name collision: "$canonical" is produced by both '
            '"$previous" and "${config.id}/${tool.name}"',
          );
        }
        usedNames[canonical] = '${config.id}/${tool.name}';
        toolToRemote[canonical] = tool.name;
        specs.add(_toSpec(config, tool, canonical));
      }

      final connection = _ServerConnection(
        config: config,
        client: client,
        toolToRemote: toolToRemote,
      );
      for (final spec in specs) {
        final remoteName = toolToRemote[spec.name]!;
        ctx.tool(spec, (input) => _call(connection, remoteName, input));
      }
      _connections.add(connection);
    }
  }

  /// Closes every connected server.
  Future<void> close() async {
    final connections = List<_ServerConnection>.of(_connections);
    _connections.clear();
    for (final connection in connections) {
      try {
        await connection.close();
      } on Object {
        // Closing is best-effort; one failure must not block the rest.
      }
    }
  }

  Future<McpClient> _connect(McpServerConfig config) async {
    final Transport transport;
    switch (config.transport) {
      case McpTransportKind.stdio:
        transport = HostStdioTransport(
          host: _host,
          argv: [...config.command, ...config.args],
          id: _permissionId(config, 'process'),
          envAllow: config.envAllow,
        );
      case McpTransportKind.http:
        transport = HostHttpTransport(
          host: _host,
          url: config.url!,
          id: _permissionId(config, 'net'),
        );
    }

    final client = McpClient(
      const Implementation(name: 'alteri-one-mcp', version: '0.1.0'),
      options: McpClientOptions(
        protocol: _protocolFor(config.protocolVersion),
        protocolVersion: config.protocolVersion,
        // An explicit legacy version uses the initialization handshake directly;
        // probing server/discover first would only time out against a legacy peer.
        useServerDiscover: _useServerDiscover(config.protocolVersion),
      ),
    );

    try {
      await client.connect(transport);
    } on Object catch (e) {
      await client.close().catchError((Object _) {});
      throw McpLoadException(config.id, 'failed to connect: $e');
    }

    final negotiated = client.getProtocolVersion();
    final agreed = config.protocolVersion;
    if (agreed != null && negotiated != agreed) {
      await client.close().catchError((Object _) {});
      throw McpLoadException(
        config.id,
        'protocol version mismatch: server negotiated "$negotiated", '
        'configuration requires "$agreed"',
      );
    }
    return client;
  }

  Future<Object?> _call(
    _ServerConnection connection,
    String remoteName,
    Map<String, Object?> input,
  ) async {
    final CallToolResult result;
    try {
      result = await connection.client.callTool(
        CallToolRequest(name: remoteName, arguments: input),
      );
    } on Object catch (e) {
      throw McpLoadException(connection.config.id, 'tools/call failed: $e');
    }
    return _resultToJson(result);
  }

  static ToolSpec _toSpec(McpServerConfig config, Tool tool, String canonical) {
    final risk = _resolveRisk(config, tool.name);
    return ToolSpec.defaults(
      name: canonical,
      llmName: canonical,
      description: tool.description ?? 'MCP tool ${tool.name}',
      risk: risk,
      // untrustedOutput defaults to true, which is what §28.3 requires.
      inputSchema: tool.inputSchema.toJson(),
    );
  }

  /// Applies `defaultRisk` and `overrides`. Server hints are advisory only and
  /// never lower the risk (docs/spec/integrations-lsp-mcp.md §28.3).
  static Risk _resolveRisk(McpServerConfig config, String remoteName) {
    final override = config.overrides[remoteName];
    if (override == null) return config.defaultRisk;
    // An override may raise the risk, never lower it below the default.
    return override.index >= config.defaultRisk.index
        ? override
        : config.defaultRisk;
  }

  static Object? _resultToJson(CallToolResult result) {
    final parts = <String>[];
    for (final content in result.content) {
      switch (content) {
        case TextContent(:final text):
          parts.add(text);
        case final UnknownContent _:
          parts.add('[unsupported content: ${content.type}]');
        default:
          parts.add('[${content.type} content omitted]');
      }
    }
    return <String, Object?>{
      'content': parts.join('\n'),
      'isError': result.isError,
    };
  }

  /// Chooses the client protocol profile for the configured version.
  static McpProtocol _protocolFor(String? version) {
    if (version == null) return McpProtocol.stable;
    if (version == stableProtocolVersion) return McpProtocol.require2026;
    return McpProtocol.legacy;
  }

  /// Whether to probe `server/discover` before the handshake.
  ///
  /// An explicit legacy version skips discovery (it would time out against a
  /// legacy peer); the default and 2026-07-28 profiles keep it.
  static bool? _useServerDiscover(String? version) {
    if (version == null || version == stableProtocolVersion) return null;
    return false;
  }

  /// Returns the `process:<id>` / `net:<host>` permission id the host checks.
  static String _permissionId(McpServerConfig config, String prefix) {
    for (final permission in config.permissions) {
      if (permission == '$prefix:${config.id}') return config.id;
    }
    for (final permission in config.permissions) {
      if (permission.startsWith('$prefix:')) {
        return permission.substring(prefix.length + 1);
      }
    }
    return config.id;
  }
}

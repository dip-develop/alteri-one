// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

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
/// protocol version, a missing secret, or a transport that failed to start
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

/// Published when a server's tools leave the snapshot after three consecutive
/// crashes (docs/spec/integrations-lsp-mcp.md §28.1).
///
/// The host maps this to an `extension.state` event on the `extensions` topic.
final class McpServerCrashed {
  /// Creates the record for [serverId].
  const new(this.serverId);

  /// The server whose tools were removed.
  final String serverId;
}

/// One connected MCP server: its client, the tool specs it contributed, and a
/// map from canonical tool name to the server-side tool name.
final class _ServerConnection {
  new({
    required this.config,
    required this.client,
    required this.toolToRemote,
    required this.tools,
  });

  final McpServerConfig config;
  final McpClient client;
  final Map<String, String> toolToRemote;
  final Map<String, ToolSpec> tools;
  // Cancelled in close() and _recordFailure(); a field cannot be checked by the
  // cancel_subscriptions lint, which only tracks locals.
  // ignore: cancel_subscriptions
  StreamSubscription<JsonRpcNotification>? subscription;

  Future<void> close() => client.close();
}

/// Connects the configured MCP servers at extension load, registers their tools
/// on the [ExtensionContext], and routes `tools/call` through the host
/// (docs/spec/integrations-lsp-mcp.md §28.3).
///
/// A name collision between two servers, a server that does not support an
/// agreed protocol version, or a missing `env_allow` secret is a load error
/// ([McpLoadException]): the whole extension refuses to load rather than
/// silently dropping tools. Server hints (`readOnlyHint`, `destructiveHint`)
/// are advisory only and never lower the configured risk (M8 Step 8). Output is
/// untrusted: text is truncated to [McpServerConfig.maxOutputBytes] and binary
/// blocks are stored as artifacts, never inlined (M8 Step 9). A
/// `notifications/tools/list_changed` refreshes the snapshot (M8 Step 10).
final class McpServerRegistry {
  /// Creates a registry that will connect the [servers] through [host].
  new({
    required HostClient host,
    required List<McpServerConfig> servers,
    Future<void> Function(McpServerCrashed crash)? onServerCrashed,
  }) : _host = host,
       _servers = servers,
       _onServerCrashed = onServerCrashed;

  final HostClient _host;
  final List<McpServerConfig> _servers;
  final Future<void> Function(McpServerCrashed crash)? _onServerCrashed;
  final List<_ServerConnection> _connections = <_ServerConnection>[];
  final Map<String, int> _consecutiveFailures = <String, int>{};
  final Set<String> _stopped = <String>{};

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
        tools: {for (final spec in specs) spec.name: spec},
      );
      for (final spec in specs) {
        final remoteName = toolToRemote[spec.name]!;
        ctx.tool(spec, (input) => _call(connection, remoteName, input));
      }
      _connections.add(connection);
      _subscribeListChanged(connection, ctx);
    }
  }

  /// Closes every connected server.
  Future<void> close() async {
    final connections = List<_ServerConnection>.of(_connections);
    _connections.clear();
    for (final connection in connections) {
      await connection.subscription?.cancel();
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

  /// Subscribes to `notifications/tools/list_changed`, refreshing the tool
  /// snapshot on receipt (M8 Step 10).
  ///
  /// A legacy peer delivers the notification as a callback; a 2026-07-28 peer
  /// delivers it on a `subscriptions/listen` stream (spike T16). Both paths
  /// call [refresh].
  void _subscribeListChanged(
    _ServerConnection connection,
    ExtensionContext ctx,
  ) {
    final client = connection.client;
    if (_isLegacy(client.getProtocolVersion())) {
      client.setNotificationHandler<JsonRpcToolListChangedNotification>(
        Method.notificationsToolsListChanged,
        (notification) => _refresh(connection, ctx),
        (params, meta) => JsonRpcToolListChangedNotification(meta: meta),
      );
      return;
    }
    // 2026-07-28: the global legacy notification is suppressed, so open a
    // subscriptions/listen stream and refresh on the matching notification.
    final subscription = client.listenSubscriptions(
      const SubscriptionsListenRequest(
        notifications: SubscriptionFilter(toolsListChanged: true),
      ),
    );
    connection.subscription = subscription.notifications.listen((message) {
      if (message.method == Method.notificationsToolsListChanged) {
        unawaited(_refresh(connection, ctx));
      }
    });
  }

  /// Re-lists a server's tools and re-registers them on [ctx], replacing the
  /// previous snapshot for that server (M8 Step 10).
  Future<void> _refresh(
    _ServerConnection connection,
    ExtensionContext ctx,
  ) async {
    final config = connection.config;
    final result = await connection.client.listTools();
    final specs = <ToolSpec>[];
    final toolToRemote = <String, String>{};
    for (final tool in result.tools) {
      final canonical = normalizeToolName(config.id, tool.name);
      toolToRemote[canonical] = tool.name;
      specs.add(_toSpec(config, tool, canonical));
    }
    connection.toolToRemote
      ..clear()
      ..addAll(toolToRemote);
    connection.tools
      ..clear()
      ..addAll({for (final spec in specs) spec.name: spec});
    for (final spec in specs) {
      final remoteName = toolToRemote[spec.name]!;
      ctx.tool(spec, (input) => _call(connection, remoteName, input));
    }
  }

  Future<Object?> _call(
    _ServerConnection connection,
    String remoteName,
    Map<String, Object?> input,
  ) async {
    if (_stopped.contains(connection.config.id)) {
      throw McpLoadException(
        connection.config.id,
        'server is stopped after repeated crashes',
      );
    }
    final CallToolResult result;
    try {
      result = await connection.client.callTool(
        CallToolRequest(name: remoteName, arguments: input),
      );
      _consecutiveFailures.remove(connection.config.id);
    } on Object catch (e) {
      await _recordFailure(connection);
      throw McpLoadException(connection.config.id, 'tools/call failed: $e');
    }
    return await _resultToJson(connection, result);
  }

  Future<void> _recordFailure(_ServerConnection connection) async {
    final id = connection.config.id;
    final failures = (_consecutiveFailures[id] ?? 0) + 1;
    _consecutiveFailures[id] = failures;
    if (failures < 3) return;
    _stopped.add(id);
    _consecutiveFailures.remove(id);
    _connections.remove(connection);
    await connection.subscription?.cancel();
    await connection.close().catchError((Object _) {});
    final handler = _onServerCrashed;
    if (handler != null) await handler(McpServerCrashed(id));
  }

  static ToolSpec _toSpec(McpServerConfig config, Tool tool, String canonical) {
    final risk = _resolveRisk(config, tool.name);
    return ToolSpec(
      canonical,
      canonical,
      tool.description ?? 'MCP tool ${tool.name}',
      risk,
      ToolSpec.defaultTimeoutMs,
      config.maxOutputBytes,
      // §28.3 requires MCP output to be untrusted; the core loop adds the taint
      // label and wraps the result (ADR-0017).
      true,
      tool.inputSchema.toJson(),
    );
  }

  /// Applies `defaultRisk` and `overrides`. Server hints are advisory only and
  /// never lower the risk (docs/spec/integrations-lsp-mcp.md §28.3): an
  /// override may raise the risk, never lower it below the default.
  static Risk _resolveRisk(McpServerConfig config, String remoteName) {
    final override = config.overrides[remoteName];
    if (override == null) return config.defaultRisk;
    return override.index >= config.defaultRisk.index
        ? override
        : config.defaultRisk;
  }

  Future<Object?> _resultToJson(
    _ServerConnection connection,
    CallToolResult result,
  ) async {
    final parts = <String>[];
    for (final content in result.content) {
      switch (content) {
        case TextContent(:final text):
          parts.add(text);
        case ImageContent(:final data, :final mimeType):
          parts.add(await _storeBinary(data, mimeType));
        case AudioContent(:final data, :final mimeType):
          parts.add(await _storeBinary(data, mimeType));
        case EmbeddedResource(:final resource):
          parts.add(await _resourceMarker(resource));
        case ResourceLink(:final uri, :final name):
          parts.add('[resource_link: $name ($uri)]');
        case final UnknownContent _:
          parts.add('[unsupported content: ${content.type}]');
      }
    }
    return <String, Object?>{
      'content': parts.join('\n'),
      'isError': result.isError,
    };
  }

  /// Stores base64 [data] as an artifact and returns a marker; binary is never
  /// inlined (section 28.3, 15.6). A host without the artifact capability
  /// refuses the write and the call fails closed; the bytes are never inlined.
  Future<String> _storeBinary(String data, String mimeType) async {
    final bytes = base64Decode(data);
    final ref = await _host.artifactStore(bytes);
    final sha = ref['sha256'];
    final size = ref['size'];
    return '[artifact: $mimeType sha256=$sha size=$size]';
  }

  Future<String> _resourceMarker(ResourceContents resource) async {
    switch (resource) {
      case BlobResourceContents(:final blob, :final mimeType):
        return await _storeBinary(blob, mimeType ?? 'application/octet-stream');
      case TextResourceContents(:final text):
        return text;
      case UnknownResourceContents(:final uri):
        return '[resource: $uri]';
    }
  }

  /// Chooses the client protocol profile for the configured version.
  static McpProtocol _protocolFor(String? version) {
    if (version == null) return McpProtocol.stable;
    if (version == stableProtocolVersion) return McpProtocol.require2026;
    return McpProtocol.legacy;
  }

  /// Whether the negotiated version is a legacy (initialization-era) one.
  static bool _isLegacy(String? version) =>
      version != null && version != stableProtocolVersion;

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

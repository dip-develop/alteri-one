// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

/// MCP client extension for AlteriOne.
///
/// Connects external MCP tool servers as AlteriOne tools. Only `PolicyGate` decides
/// whether a tool runs; the model cannot choose a server directly. Stricter rules
/// apply: see `docs/spec/integrations-lsp-mcp.md`, section 28.3.
///
/// The extension is built on `mcp_dart` (ADR-0002, confirmed by spike T16). It
/// reaches stdio servers through the host process capability and Streamable HTTP
/// servers through the host HTTP capability (ADR-0033); it never touches
/// `dart:io` or `package:http`, so the same code runs built-in and loaded
/// (extensions/AGENTS.md).
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

import 'package:alteri_one_sdk/alteri_one_sdk.dart';

import 'src/server_config.dart';
import 'src/server_registry.dart';

export 'src/host_http_transport.dart';
export 'src/host_stdio_transport.dart';
export 'src/server_config.dart';
export 'src/server_registry.dart';
export 'src/tool_name.dart';

/// The `alteri_one_ext_mcp` extension: connects the configured MCP servers and
/// registers their tools.
///
/// The same [register] runs built-in (the build entry point calls it directly)
/// and loaded (through `runExtension`). Connection happens at load: a server
/// that fails to start, does not support an agreed protocol version, or
/// produces a colliding tool name aborts the load with [McpLoadException]
/// (docs/spec/integrations-lsp-mcp.md §28.3).
final class McpExtension implements AlteriOneExtension {
  /// Creates the extension.
  ///
  /// The server list is read from the host-delivered `mcp` block through
  /// `ExtensionContext.config('mcp')` in [register] (M8 Step 4; Option A), so
  /// the same source runs built-in and loaded. An absent block registers no
  /// tools. [onServerCrashed] is invoked when a server's tools are removed
  /// after three consecutive crashes (M8 Step 10); the host maps it to an
  /// `extensions` event.
  new({Future<void> Function(McpServerCrashed crash)? onServerCrashed})
    : // The field name differs from the parameter, so an initializing formal
      // cannot be used.
      // ignore: prefer_initializing_formals
      _onServerCrashed = onServerCrashed;

  final Future<void> Function(McpServerCrashed crash)? _onServerCrashed;

  McpServerRegistry? _registry;

  @override
  void register(ExtensionContext ctx) {
    final block = ctx.config('mcp');
    final servers = block is Map
        ? parseMcpServers(block.cast<String, Object?>())
        : const <McpServerConfig>[];
    // Connection is asynchronous; the host awaits the returned future before the
    // extension is considered loaded (docs/spec/extensions.md §11.6). The
    // registry is retained so the host can close it on shutdown.
    final registry = McpServerRegistry(
      host: ctx.host,
      servers: servers,
      onServerCrashed: _onServerCrashed,
    );
    _registry = registry;
    _ready = registry.connectAndRegister(ctx);
  }

  /// Completes once every configured server has connected and its tools are
  /// registered, or completes with an error if the load fails.
  Future<void> get ready => _ready ?? Future<void>.value();

  Future<void>? _ready;

  /// Closes every connected server. The host calls this when the extension is
  /// drained or the daemon stops (ADR-0033).
  Future<void> close() async {
    await _registry?.close();
  }
}

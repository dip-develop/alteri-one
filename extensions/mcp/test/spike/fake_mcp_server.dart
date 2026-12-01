// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:mcp_dart/mcp_dart.dart';

/// Fake MCP server used by `spike_mcp_dart_test.dart`.
///
/// Runs over stdio. With `--legacy` it uses the MCP 2025-11-25 profile, where a
/// global `notifications/tools/list_changed` is allowed; the server emits one
/// shortly after startup so the client's `setNotificationHandler` callback can
/// be observed. Without the flag it uses the default `stable` profile.
Future<void> main(List<String> args) async {
  final legacy = args.contains('--legacy');

  final server = McpServer(
    const Implementation(name: 'fake-stdio-server', version: '0.1.0'),
    options: McpServerOptions(
      protocol: legacy ? McpProtocol.legacy : McpProtocol.stable,
      capabilities: const ServerCapabilities(
        tools: ServerCapabilitiesTools(listChanged: true),
      ),
    ),
  );

  server.registerTool(
    'echo',
    description: 'Echo a message',
    inputSchema: JsonSchema.object(
      properties: {'message': JsonSchema.string()},
      required: ['message'],
    ),
    callback: (args, extra) async =>
        CallToolResult(content: [TextContent(text: args['message'] as String)]),
  );

  server.registerTool(
    'add',
    description: 'Add two numbers',
    inputSchema: JsonSchema.object(
      properties: {'a': JsonSchema.number(), 'b': JsonSchema.number()},
      required: ['a', 'b'],
    ),
    callback: (args, extra) async {
      final sum = (args['a'] as num) + (args['b'] as num);
      return CallToolResult(content: [TextContent(text: '$sum')]);
    },
  );

  final transport = StdioServerTransport();
  await server.connect(transport);

  // Emit a single list_changed once the client has had time to connect and
  // issue its first listTools. Only the legacy profile forwards this globally.
  Timer(const Duration(milliseconds: 800), _notifyListChanged(server));
}

void Function() _notifyListChanged(McpServer server) => () {
  server.sendToolListChanged();
};

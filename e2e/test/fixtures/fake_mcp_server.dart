// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:mcp_dart/mcp_dart.dart';

/// Fake MCP server used by the M8 end-to-end test.
///
/// Runs over stdio. It always registers the `echo` tool, which returns the
/// text `called echo`. With `--legacy` it uses the MCP 2025-11-25 profile,
/// where a global `notifications/tools/list_changed` is allowed; after a short
/// delay it registers a second tool, `search`, and emits one list_changed so
/// the client's snapshot refresh (M8 Step 10) can be observed. Without the flag
/// it uses the default `stable` profile and registers only `echo`.
Future<void> main(List<String> args) async {
  final legacy = args.contains('--legacy');

  final server = McpServer(
    const Implementation(name: 'fake-mcp-server', version: '0.1.0'),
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
        const CallToolResult(content: [TextContent(text: 'called echo')]),
  );

  final transport = StdioServerTransport();
  await server.connect(transport);

  if (legacy) {
    // Register `search` and emit list_changed once the client has had time to
    // connect and issue its first listTools. Only the legacy profile forwards
    // this globally.
    Timer(const Duration(milliseconds: 300), () {
      server.registerTool(
        'search',
        description: 'Search for a term',
        inputSchema: JsonSchema.object(
          properties: {'query': JsonSchema.string()},
          required: ['query'],
        ),
        callback: (args, extra) async =>
            const CallToolResult(content: [TextContent(text: 'called search')]),
      );
      server.sendToolListChanged();
    });
  }
}

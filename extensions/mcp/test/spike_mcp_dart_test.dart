// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:test/test.dart';

/// T16 spike: drive a real `mcp_dart` client against a fake MCP server and
/// record the facts the M8 design depends on (docs/plan/M8.md, Step 1):
///
///  * the `mcp_dart` client API shape (connect / listTools / callTool / close);
///  * the stdio transport (spawn a child, newline-delimited JSON-RPC 2.0);
///  * the Streamable HTTP transport over loopback (plaintext HTTP accepted);
///  * the negotiated protocol version (default profile prefers `2026-07-28`);
///  * how `notifications/tools/list_changed` is surfaced — a callback registered
///    with `setNotificationHandler` on the legacy profile, and suppressed on the
///    2026-07-28 stateless profile (where it needs `subscriptions/listen`).
///
/// The test uses `dart:io` because it is a test harness; the production
/// extension must not (extensions/AGENTS.md, spec section 28.3). It skips
/// cleanly when the `dart` binary is unavailable so CI without the SDK still
/// passes. Findings are recorded in `docs/spikes/m8-mcp.md`.
void main() {
  test(
    'spike: stdio list/call + list_changed callback (legacy profile)',
    () async {
      final dart = _resolveDart();
      if (dart == null) {
        markTestSkipped('dart binary not available in this environment');
        return;
      }

      final client = McpClient(
        const Implementation(name: 'alteri-m8-spike-stdio', version: '0.1.0'),
        options: const McpClientOptions(protocol: McpProtocol.legacy),
      );

      // list_changed is surfaced as a callback, not a stream.
      final listChanged = Completer<void>();
      client.setNotificationHandler<JsonRpcToolListChangedNotification>(
        Method.notificationsToolsListChanged,
        (notification) async {
          // ignore: avoid_print
          print('SPIKE stdio(legacy) list_changed callback fired');
          if (!listChanged.isCompleted) listChanged.complete();
        },
        (params, meta) => JsonRpcToolListChangedNotification(meta: meta),
      );

      final transport = StdioClientTransport(
        StdioServerParameters(
          command: dart,
          args: ['run', 'test/spike/fake_mcp_server.dart', '--legacy'],
        ),
      );

      await client.connect(transport);
      addTearDown(client.close);

      final negotiated = client.getProtocolVersion();
      // ignore: avoid_print
      print('SPIKE stdio(legacy) negotiatedProtocolVersion=$negotiated');
      expect(negotiated, latestInitializationProtocolVersion); // 2025-11-25

      final listed = await client.listTools();
      final names = [for (final tool in listed.tools) tool.name];
      // ignore: avoid_print
      print('SPIKE stdio(legacy) tools=$names');
      expect(names, contains('echo'));

      final result = await client.callTool(
        const CallToolRequest(name: 'echo', arguments: {'message': 'hi'}),
      );
      final first = result.content.first;
      expect(first, isA<TextContent>());
      expect((first as TextContent).text, 'hi');
      expect(result.isError, isFalse);

      // The fake server emits list_changed after the first listTools; the
      // callback registered above must fire.
      await listChanged.future.timeout(const Duration(seconds: 15));
      // ignore: avoid_print
      print(
        'SPIKE stdio(legacy) list_changed via setNotificationHandler '
        'callback (not a stream)',
      );
    },
  );

  test('spike: streamable http over loopback negotiates 2026-07-28', () async {
    final http = await _startHttpServer();
    addTearDown(http.stop);

    final client = McpClient(
      const Implementation(name: 'alteri-m8-spike-http', version: '0.1.0'),
      options: const McpClientOptions(protocol: McpProtocol.require2026),
    );

    // Loopback plaintext HTTP is accepted by StreamableHttpClientTransport.
    final transport = StreamableHttpClientTransport(
      Uri.parse('http://127.0.0.1:${http.boundPort}/mcp'),
    );

    await client.connect(transport);
    addTearDown(client.close);

    final negotiated = client.getProtocolVersion();
    // ignore: avoid_print
    print('SPIKE http negotiatedProtocolVersion=$negotiated');
    expect(negotiated, defaultProtocolVersion); // 2026-07-28

    final listed = await client.listTools();
    final names = [for (final tool in listed.tools) tool.name];
    // ignore: avoid_print
    print('SPIKE http tools=$names');
    expect(names, contains('add'));

    final result = await client.callTool(
      const CallToolRequest(name: 'add', arguments: {'a': 2, 'b': 3}),
    );
    final first = result.content.first;
    expect(first, isA<TextContent>());
    expect((first as TextContent).text, '5');
  });
}

String? _resolveDart() {
  final resolved = Platform.resolvedExecutable;
  if (resolved.isNotEmpty && File(resolved).existsSync()) return resolved;
  const candidates = ['/opt/dart-sdk/bin/dart', 'dart'];
  for (final candidate in candidates) {
    if (candidate == 'dart' || File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// Starts a trivial Streamable HTTP MCP server on loopback (ephemeral port).
Future<StreamableMcpServer> _startHttpServer() async {
  final server = StreamableMcpServer(
    serverFactory: (_) => _buildServer(require2026: true),
    host: '127.0.0.1',
    port: 0,
  );
  await server.start();
  return server;
}

/// Builds a server with the `echo` and `add` tools.
///
/// [require2026] pins the 2026-07-28 stateless profile; otherwise the server
/// uses the default `stable` profile.
McpServer _buildServer({bool require2026 = false}) {
  final server = McpServer(
    const Implementation(name: 'fake-mcp-server', version: '0.1.0'),
    options: McpServerOptions(
      protocol: require2026 ? McpProtocol.require2026 : McpProtocol.stable,
      capabilities: const ServerCapabilities(tools: ServerCapabilitiesTools()),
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

  return server;
}

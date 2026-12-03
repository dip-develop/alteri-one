// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_ext_mcp/alteri_one_ext_mcp.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// A fake HTTP MCP server driven through a fake [HostClient].
///
/// The production extension reaches an HTTP server only through the host HTTP
/// capability (ADR-0033); the fake host plays the server: it decodes the
/// JSON-RPC request the transport POSTs and enqueues the response body for
/// [HostClient.netReadBody]. It also enforces the `net:<host>` permission the
/// way the real host does, so a request without the grant throws
/// [HostCallException] with code `forbidden`.
final class _FakeHttpHost implements HostClient {
  new({required this.respond, this.grantedHosts = const {'127.0.0.1'}});

  final Object? Function(Map<String, Object?> request) respond;
  final Set<String> grantedHosts;

  final Map<String, _FakeResponse> _responses = <String, _FakeResponse>{};
  final List<String> requests = <String>[];
  var _seq = 0;

  @override
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  }) async {
    final uri = Uri.parse(url);
    // The host enforces the exact-host `net:<host>` permission.
    if (!grantedHosts.contains(uri.host)) {
      throw const HostCallException(
        'forbidden',
        'net permission denied for host',
      );
    }
    requests.add(url);
    final request = jsonDecode(utf8.decode(body ?? const [])) as Map;
    final responseBody = respond(request.cast<String, Object?>());
    final handle = NetHandle('http-${_seq++}');
    final response = const NetResponse(200, {
      'content-type': 'application/json',
      'mcp-session-id': 'session-1',
    });
    _responses[handle.id] = _FakeResponse(
      utf8.encode('${jsonEncode(responseBody)}\n'),
    );
    return (handle: handle, response: response);
  }

  @override
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536}) async {
    final response = _responses[handle.id];
    if (response == null) return const NetRead(<int>[], true);
    if (response.body.isEmpty) return const NetRead(<int>[], true);
    final chunk = response.body;
    response.body = <int>[];
    return NetRead(chunk, false);
  }

  @override
  Future<void> netClose(NetHandle handle) async {
    _responses.remove(handle.id);
  }

  @override
  Future<String> read(String path) async => throw UnsupportedError('read');

  @override
  Future<void> write(String path, String content) async =>
      throw UnsupportedError('write');

  @override
  Future<void> create(String path, String content) async =>
      throw UnsupportedError('create');

  @override
  Future<void> delete(String path) async => throw UnsupportedError('delete');

  @override
  Future<List<String>> list(String path) async =>
      throw UnsupportedError('list');

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      throw UnsupportedError('search');

  @override
  Future<Map<String, Object?>> shell(List<String> argv) async =>
      throw UnsupportedError('shell');

  @override
  Future<String> secret(String name) async => throw UnsupportedError('secret');

  @override
  Future<String> netGet(String uri) async => throw UnsupportedError('netGet');

  @override
  Future<String> memoryStore(Map<String, Object?> draft) async =>
      throw UnsupportedError('memoryStore');

  @override
  Future<List<Map<String, Object?>>> memoryRecall(String query) async =>
      throw UnsupportedError('memoryRecall');

  @override
  Future<Map<String, Object?>> artifactStore(List<int> data) async =>
      throw UnsupportedError('artifactStore');

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) async => throw UnsupportedError('processStart');

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) async =>
      throw UnsupportedError('processWriteStdin');

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) async => throw UnsupportedError('processReadStdout');

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) async => throw UnsupportedError('processReadStderr');

  @override
  Future<void> processKill(ProcessHandle handle) async =>
      throw UnsupportedError('processKill');
}

/// The per-response body buffer.
final class _FakeResponse {
  new(this.body);

  List<int> body;
}

/// An [ExtensionContext] that records registered tools and exposes [host].
final class _FakeContext implements ExtensionContext {
  new(this.host);

  @override
  final HostClient host;

  final Map<String, ToolHandler> tools = <String, ToolHandler>{};

  @override
  void tool(ToolSpec spec, ToolHandler handler) => tools[spec.name] = handler;

  @override
  void observe(StateTopic topic, OnEvent handler) {}

  @override
  void provideMemoryBackend(MemoryBackendHandle backend) {}

  @override
  String? workspaceRoot() => null;

  @override
  Object? config(String block) => null;
}

Map<String, Object?> _ok(Object? id, Object? result) => <String, Object?>{
  'jsonrpc': '2.0',
  'id': id,
  'result': result,
};

/// A responder that serves `initialize`, `tools/list`, and `tools/call`.
Object? Function(Map<String, Object?>) _standardResponder({
  required List<Map<String, Object?>> tools,
  String negotiatedVersion = '2025-11-25',
}) {
  return (request) {
    final method = request['method'];
    final id = request['id'];
    switch (method) {
      case 'initialize':
        return _ok(id, {
          'protocolVersion': negotiatedVersion,
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': {'name': 'fake-http', 'version': '0.1.0'},
        });
      case 'tools/list':
        return _ok(id, {'tools': tools});
      case 'tools/call':
        final params = request['params'];
        final name = params is Map ? params['name'] : null;
        return _ok(id, {
          'content': [
            {'type': 'text', 'text': 'called $name'},
          ],
          'isError': false,
        });
      default:
        return null;
    }
  };
}

void main() {
  group('HostHttpTransport address rules', () {
    test('allows a loopback http url', () {
      final host = _FakeHttpHost(respond: _standardResponder(tools: const []));
      expect(
        () => HostHttpTransport(host: host, url: 'http://127.0.0.1:8080/mcp'),
        returnsNormally,
      );
    });

    test('allows a loopback http url on localhost', () {
      final host = _FakeHttpHost(respond: _standardResponder(tools: const []));
      expect(
        () => HostHttpTransport(host: host, url: 'http://localhost:8080/mcp'),
        returnsNormally,
      );
    });

    test('rejects a non-loopback http url (no TLS)', () {
      final host = _FakeHttpHost(respond: _standardResponder(tools: const []));
      expect(
        () => HostHttpTransport(host: host, url: 'http://example.com/mcp'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message?.toString() ?? '',
            'message',
            contains('HTTPS'),
          ),
        ),
      );
    });

    test('allows a non-loopback https url', () {
      final host = _FakeHttpHost(respond: _standardResponder(tools: const []));
      expect(
        () => HostHttpTransport(host: host, url: 'https://example.com/mcp'),
        returnsNormally,
      );
    });

    test('rejects a url with a non-http scheme', () {
      final host = _FakeHttpHost(respond: _standardResponder(tools: const []));
      expect(
        () => HostHttpTransport(host: host, url: 'ftp://example.com/mcp'),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('McpServerRegistry http', () {
    test('connects over loopback and registers tools', () async {
      final host = _FakeHttpHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'add',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'calc',
            transport: McpTransportKind.http,
            url: 'http://127.0.0.1:8080/mcp',
            permissions: ['net:127.0.0.1'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      expect(ctx.tools.keys, contains('mcp__calc_add'));
    });

    test('enforces the net: permission (host denies the request)', () async {
      final host = _FakeHttpHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'add',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
        // The host only grants a different host than the url uses.
        grantedHosts: {'other.example'},
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'calc',
            transport: McpTransportKind.http,
            url: 'http://127.0.0.1:8080/mcp',
            permissions: ['net:other.example'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await expectLater(
        registry.connectAndRegister(ctx),
        throwsA(isA<McpLoadException>()),
      );
    });

    test(
      'rejects a negotiated version that differs from the agreed one',
      () async {
        final host = _FakeHttpHost(
          respond: _standardResponder(
            tools: [
              {
                'name': 'add',
                'inputSchema': {'type': 'object'},
              },
            ],
          ),
        );
        final ctx = _FakeContext(host);
        final registry = McpServerRegistry(
          host: host,
          servers: [
            const McpServerConfig(
              id: 'calc',
              transport: McpTransportKind.http,
              url: 'http://127.0.0.1:8080/mcp',
              permissions: ['net:127.0.0.1'],
              protocolVersion: '2025-06-18',
            ),
          ],
        );
        addTearDown(registry.close);

        await expectLater(
          registry.connectAndRegister(ctx),
          throwsA(
            isA<McpLoadException>().having(
              (e) => e.message,
              'message',
              contains('protocol version mismatch'),
            ),
          ),
        );
      },
    );
  });
}

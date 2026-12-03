// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_ext_mcp/alteri_one_ext_mcp.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// A fake MCP stdio server driven through a fake [HostClient].
///
/// The production extension reaches a stdio server only through the host process
/// capability (ADR-0033); the fake host plays the child: it decodes the
/// newline-delimited JSON-RPC 2.0 frames the client writes to stdin and enqueues
/// the server's responses on stdout. [respond] decides each reply; returning
/// `null` means "no response" (a notification).
///
/// Each [processStart] returns a distinct handle with its own stdin/stdout
/// buffers, so a test can drive several servers through one host without their
/// read pumps stealing each other's responses.
final class _FakeStdioHost implements HostClient {
  new({required this.respond, this.secrets = const {}});

  final Object? Function(Map<String, Object?> request) respond;

  /// The secret store the fake host resolves `env_allow` names against, the way
  /// the real host resolves `${env:...}` (M8 Step 7).
  final Map<String, String> secrets;

  /// The environment each started child resolved to, keyed by handle id.
  final Map<String, Map<String, String>> resolvedEnvs = {};

  /// The bytes stored through [artifactStore], in order.
  final List<List<int>> artifacts = <List<int>>[];

  final Map<String, _FakeProcess> _processes = <String, _FakeProcess>{};
  var _seq = 0;

  _FakeProcess _state(ProcessHandle handle) =>
      _processes[handle.id] ??
      (throw StateError('unknown process ${handle.id}'));

  /// The most recently started process handle (the single server under test).
  ProcessHandle get lastHandle => ProcessHandle(_processes.keys.last);

  /// The JSON-RPC frames written to the process [handle] so far.
  List<Map<String, Object?>> writtenFrames(ProcessHandle handle) =>
      _state(handle).writtenFrames();

  /// Waits until at least [count] frames have been written to [handle].
  Future<void> waitForWritten(ProcessHandle handle, int count) =>
      _state(handle).waitForWritten(count);

  /// Pushes a server-initiated frame (a notification) to [handle]'s stdout.
  void pushFrame(ProcessHandle handle, Map<String, Object?> frame) =>
      _state(handle).writeStdout(utf8.encode('${jsonEncode(frame)}\n'));

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _state(handle).readStdout();

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) async =>
      _state(handle).writeStdin(data);

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) async {
    // The host resolves each allowlisted name from the secret store; a missing
    // secret fails the start (fail-closed, M8 Step 7).
    final env = <String, String>{};
    for (final name in envAllow) {
      final value = secrets[name];
      if (value == null) {
        throw HostCallException('forbidden', 'host.secret:$name');
      }
      env[name] = value;
    }
    final handle = ProcessHandle('fake-stdio-${_seq++}');
    _processes[handle.id] = _FakeProcess(respond);
    resolvedEnvs[handle.id] = env;
    return handle;
  }

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) async => const ProcessRead(<int>[], true);

  @override
  Future<void> processKill(ProcessHandle handle) async {}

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
  Future<Map<String, Object?>> artifactStore(List<int> data) async {
    artifacts.add(data);
    return {'sha256': 'sha256-${artifacts.length}', 'size': data.length};
  }

  @override
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  }) async => throw UnsupportedError('netRequest');

  @override
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536}) async =>
      throw UnsupportedError('netReadBody');

  @override
  Future<void> netClose(NetHandle handle) async =>
      throw UnsupportedError('netClose');
}

/// The per-process state of one fake stdio child.
final class _FakeProcess {
  new(this.respond);

  final Object? Function(Map<String, Object?> request) respond;
  final List<int> stdin = <int>[];
  final List<ProcessRead> _stdout = <ProcessRead>[];
  final List<void Function()> _waiters = <void Function()>[];
  var _answered = 0;
  var _eof = false;

  void writeStdout(List<int> bytes) {
    _stdout.add(ProcessRead(bytes, false));
    _notify();
  }

  void closeStdout() {
    _eof = true;
    _notify();
  }

  List<Map<String, Object?>> writtenFrames() {
    final frames = <Map<String, Object?>>[];
    for (final line in utf8.decode(stdin).split('\n')) {
      if (line.trim().isEmpty) continue;
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) frames.add(decoded);
    }
    return frames;
  }

  Future<void> waitForWritten(int count) {
    if (writtenFrames().length >= count) return Future<void>.value();
    final completer = Completer<void>();
    void waiter() {
      if (writtenFrames().length >= count && !completer.isCompleted) {
        completer.complete();
      }
    }

    _waiters.add(waiter);
    return completer.future.timeout(const Duration(seconds: 5));
  }

  void _notify() {
    for (final waiter in List.of(_waiters)) {
      waiter();
    }
  }

  Future<ProcessRead> readStdout() async {
    if (_stdout.isNotEmpty) return _stdout.removeAt(0);
    if (_eof) return const ProcessRead(<int>[], true);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    return const ProcessRead(<int>[], false);
  }

  void writeStdin(List<int> data) {
    stdin.addAll(data);
    final lines = utf8.decode(stdin).split('\n');
    for (var i = _answered; i < lines.length; i++) {
      final line = lines[i];
      if (line.trim().isEmpty) continue;
      _answered = i + 1;
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, Object?>) continue;
      final response = respond(decoded);
      if (response != null) {
        writeStdout(utf8.encode('${jsonEncode(response)}\n'));
      }
    }
    _notify();
  }
}

/// An [ExtensionContext] that records registered tools and exposes [host].
final class _FakeContext implements ExtensionContext {
  new(this.host);

  @override
  final HostClient host;

  final Map<String, ToolHandler> tools = <String, ToolHandler>{};

  /// The specs registered so far, keyed by canonical name.
  final Map<String, ToolSpec> specs = <String, ToolSpec>{};

  @override
  void tool(ToolSpec spec, ToolHandler handler) {
    tools[spec.name] = handler;
    specs[spec.name] = spec;
  }

  @override
  void observe(StateTopic topic, OnEvent handler) {}

  @override
  void provideMemoryBackend(MemoryBackendHandle backend) {}

  @override
  String? workspaceRoot() => null;

  @override
  Object? config(String block) => null;
}

/// Builds a JSON-RPC response envelope echoing [id].
Map<String, Object?> _ok(Object? id, Object? result) => <String, Object?>{
  'jsonrpc': '2.0',
  'id': id,
  'result': result,
};

/// A responder that serves `initialize`, `tools/list`, and `tools/call` for the
/// given [tools] (name → input schema) and [negotiatedVersion].
Object? Function(Map<String, Object?>) _standardResponder({
  required List<Map<String, Object?>> tools,
  String negotiatedVersion = '2025-11-25',
  Map<String, Object?>? callResult,
}) {
  return (request) {
    final method = request['method'];
    final id = request['id'];
    switch (method) {
      case 'initialize':
        return _ok(id, {
          'protocolVersion': negotiatedVersion,
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': {'name': 'fake', 'version': '0.1.0'},
        });
      case 'tools/list':
        return _ok(id, {'tools': tools});
      case 'tools/call':
        final params = request['params'];
        final name = params is Map ? params['name'] : null;
        return _ok(
          id,
          callResult ??
              {
                'content': [
                  {'type': 'text', 'text': 'called $name'},
                ],
                'isError': false,
              },
        );
      default:
        // Notifications (no id) and unknown methods get no response.
        return null;
    }
  };
}

void main() {
  group('McpServerRegistry stdio', () {
    test(
      'registers tools/list results as mcp__{server}_{tool} ToolSpecs',
      () async {
        final host = _FakeStdioHost(
          respond: _standardResponder(
            tools: [
              {
                'name': 'echo',
                'description': 'Echo a message',
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'message': {'type': 'string'},
                  },
                  'required': ['message'],
                },
              },
            ],
          ),
        );
        final ctx = _FakeContext(host);
        final registry = McpServerRegistry(
          host: host,
          servers: [
            const McpServerConfig(
              id: 'issues',
              command: ['fake-server'],
              protocolVersion: '2025-11-25',
            ),
          ],
        );
        addTearDown(registry.close);

        await registry.connectAndRegister(ctx);

        expect(ctx.tools.keys, contains('mcp__issues_echo'));
      },
    );

    test('routes tools/call through the host to the server', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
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
            id: 'issues',
            command: ['fake-server'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);
      await registry.connectAndRegister(ctx);

      final handler = ctx.tools['mcp__issues_echo']!;
      final output = await handler({'message': 'hi'});

      // The fake server's tools/call result is unwrapped to a JSON map.
      expect(output, isA<Map<String, Object?>>());
      expect((output as Map)['isError'], isFalse);
      // The tools/call request reached the server with the right tool name.
      final calls = host
          .writtenFrames(host.lastHandle)
          .where((f) => f['method'] == 'tools/call')
          .toList();
      expect(calls, isNotEmpty);
      final params = calls.last['params'] as Map;
      expect(params['name'], 'echo');
    });

    test('normalizes server and tool names to [a-z0-9_]', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'Get User!',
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
            id: 'My Server',
            command: ['fake-server'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);
      await registry.connectAndRegister(ctx);

      expect(ctx.tools.keys, contains('mcp__my_server_get_user_'));
    });

    test('appends a short hash when the name exceeds 48 characters', () async {
      final longTool = 'a' * 60;
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': longTool,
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
            id: 'srv',
            command: ['fake-server'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);
      await registry.connectAndRegister(ctx);

      final name = ctx.tools.keys.single;
      expect(name.length, lessThanOrEqualTo(48));
      expect(name, startsWith('mcp__srv_'));
      // The hash suffix is 8 hex chars after the final underscore.
      expect(name, matches(RegExp(r'_[0-9a-f]{8}$')));
    });

    test('a tool-name collision is a load error', () async {
      // Two servers whose normalized names collide.
      final host = _FakeStdioHost(
        respond: (request) {
          final method = request['method'];
          final id = request['id'];
          if (method == 'initialize') {
            return _ok(id, {
              'protocolVersion': '2025-11-25',
              'capabilities': {'tools': <String, Object?>{}},
              'serverInfo': {'name': 'fake', 'version': '0.1.0'},
            });
          }
          if (method == 'tools/list') {
            // Both servers expose a tool that normalizes to the same name.
            return _ok(id, {
              'tools': [
                {
                  'name': 'do-thing',
                  'inputSchema': {'type': 'object'},
                },
              ],
            });
          }
          return null;
        },
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'a-b',
            command: ['fake-server'],
            protocolVersion: '2025-11-25',
          ),
          const McpServerConfig(
            id: 'a_b',
            command: ['fake-server'],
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

    test('an unsupported protocol version is rejected', () async {
      // The client uses the legacy profile; a server that answers with a
      // stateless-only version cannot be negotiated and the load fails.
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
              'inputSchema': {'type': 'object'},
            },
          ],
          negotiatedVersion: '2026-07-28',
        ),
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'srv',
            command: ['fake-server'],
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

    test('a negotiated version that differs from the agreed one is rejected', () async {
      // The client accepts any legacy version the server picks; the registry
      // then rejects a negotiated version that differs from the configured one.
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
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
            id: 'srv',
            command: ['fake-server'],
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
    });
  });

  group('McpServerRegistry env_allow (Step 7)', () {
    test('the child environment contains only the env_allow names', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
        secrets: const {'TOKEN': 'secret-token', 'REGION': 'eu'},
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'srv',
            command: ['fake-server'],
            envAllow: ['TOKEN', 'REGION'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      expect(host.resolvedEnvs[host.lastHandle.id], {
        'TOKEN': 'secret-token',
        'REGION': 'eu',
      });
    });

    test('an unlisted variable is never passed to the child', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
        secrets: const {'TOKEN': 'secret-token', 'OTHER': 'do-not-pass'},
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'srv',
            command: ['fake-server'],
            envAllow: ['TOKEN'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      final env = host.resolvedEnvs[host.lastHandle.id]!;
      expect(env.keys, isNot(contains('OTHER')));
      expect(env.keys, ['TOKEN']);
    });

    test('a missing env_allow secret fails the load', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
        // No secret named MISSING.
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'srv',
            command: ['fake-server'],
            envAllow: ['MISSING'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await expectLater(
        registry.connectAndRegister(ctx),
        throwsA(isA<McpLoadException>()),
      );
      expect(ctx.tools, isEmpty);
    });
  });

  group('McpServerRegistry risk mapping (Step 8)', () {
    test('applies default_risk to every tool', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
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
            id: 'srv',
            command: ['fake-server'],
            defaultRisk: Risk.destructive,
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      expect(ctx.specs['mcp__srv_echo']!.risk, Risk.destructive);
    });

    test('an override raises the risk above the default', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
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
            id: 'srv',
            command: ['fake-server'],
            overrides: {'echo': Risk.destructive},
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      expect(ctx.specs['mcp__srv_echo']!.risk, Risk.destructive);
    });

    test('an override never lowers the risk below the default', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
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
            id: 'srv',
            command: ['fake-server'],
            defaultRisk: Risk.destructive,
            // A read-only override must not lower a destructive default.
            overrides: {'echo': Risk.read},
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      expect(ctx.specs['mcp__srv_echo']!.risk, Risk.destructive);
    });

    test('a readOnlyHint never lowers the configured risk', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
              'inputSchema': {'type': 'object'},
              // The server claims the tool is read-only.
              'annotations': {'readOnlyHint': true},
            },
          ],
        ),
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'srv',
            command: ['fake-server'],
            defaultRisk: Risk.destructive,
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      // The hint is advisory only: the configured risk stands.
      expect(ctx.specs['mcp__srv_echo']!.risk, Risk.destructive);
    });
  });

  group('McpServerRegistry untrusted output (Step 9)', () {
    test('marks MCP tools untrustedOutput', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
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
            id: 'srv',
            command: ['fake-server'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      expect(ctx.specs['mcp__srv_echo']!.untrustedOutput, isTrue);
    });

    test('carries maxOutputBytes from the server config', () async {
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'echo',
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
            id: 'srv',
            command: ['fake-server'],
            maxOutputBytes: 32,
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);

      await registry.connectAndRegister(ctx);

      // The core loop truncates to this limit (tool_output_test.dart).
      expect(ctx.specs['mcp__srv_echo']!.maxOutputBytes, 32);
    });

    test('stores a binary block as an artifact and never inlines it', () async {
      final png = base64Encode(<int>[1, 2, 3, 4]);
      final host = _FakeStdioHost(
        respond: _standardResponder(
          tools: [
            {
              'name': 'shot',
              'inputSchema': {'type': 'object'},
            },
          ],
          callResult: {
            'content': [
              {'type': 'image', 'data': png, 'mimeType': 'image/png'},
            ],
            'isError': false,
          },
        ),
      );
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'srv',
            command: ['fake-server'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);
      await registry.connectAndRegister(ctx);

      final output = await ctx.tools['mcp__srv_shot']!({}) as Map;
      final content = output['content'] as String;

      // The bytes were stored, not inlined.
      expect(host.artifacts, hasLength(1));
      expect(content, isNot(contains(png)));
      expect(content, contains('[artifact: image/png'));
      expect(content, contains('sha256=sha256-1'));
    });
  });

  group('McpServerRegistry list_changed (Step 10)', () {
    test('refreshes the tool snapshot on list_changed', () async {
      final tools = <Map<String, Object?>>[
        {
          'name': 'echo',
          'inputSchema': {'type': 'object'},
        },
      ];
      final host = _FakeStdioHost(respond: _standardResponder(tools: tools));
      final ctx = _FakeContext(host);
      final registry = McpServerRegistry(
        host: host,
        servers: [
          const McpServerConfig(
            id: 'srv',
            command: ['fake-server'],
            protocolVersion: '2025-11-25',
          ),
        ],
      );
      addTearDown(registry.close);
      await registry.connectAndRegister(ctx);
      expect(ctx.tools.keys, contains('mcp__srv_echo'));

      // The server adds a tool and announces it.
      tools.add({
        'name': 'search',
        'inputSchema': {'type': 'object'},
      });
      host.pushFrame(host.lastHandle, {
        'jsonrpc': '2.0',
        'method': 'notifications/tools/list_changed',
      });

      // The refresh re-lists and re-registers asynchronously.
      for (var i = 0; i < 200; i++) {
        if (ctx.tools.keys.contains('mcp__srv_search')) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(ctx.tools.keys, contains('mcp__srv_search'));
      expect(ctx.tools.keys, contains('mcp__srv_echo'));
    });
  });

  group('parseMcpServers (Step 4 config delivery)', () {
    test('parses a delivered mcp block into configs', () {
      final configs = parseMcpServers({
        'servers': {
          'issues': {
            'transport': 'stdio',
            'command': ['example-mcp-server', '--stdio'],
            'args': ['--verbose'],
            'permissions': ['process:example-mcp-server'],
            'env_allow': ['ISSUES_TOKEN'],
            'max_output_bytes': 4096,
            'tools': {
              'default_risk': 'external',
              'overrides': {'create_issue': 'destructive'},
            },
          },
          'remote': {'transport': 'http', 'url': 'https://mcp.example.net'},
        },
      });

      expect(configs, hasLength(2));
      final issues = configs.firstWhere((c) => c.id == 'issues');
      expect(issues.transport, McpTransportKind.stdio);
      expect(issues.command, ['example-mcp-server', '--stdio']);
      expect(issues.args, ['--verbose']);
      expect(issues.envAllow, ['ISSUES_TOKEN']);
      expect(issues.maxOutputBytes, 4096);
      expect(issues.defaultRisk, Risk.external);
      expect(issues.overrides, {'create_issue': Risk.destructive});

      final remote = configs.firstWhere((c) => c.id == 'remote');
      expect(remote.transport, McpTransportKind.http);
      expect(remote.url, 'https://mcp.example.net');
    });

    test('an absent servers block yields no configs', () {
      expect(parseMcpServers({}), isEmpty);
    });

    test('rejects a stdio server without a command', () {
      expect(
        () => parseMcpServers({
          'servers': {
            'bad': {'transport': 'stdio'},
          },
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects an unknown key', () {
      expect(
        () => parseMcpServers({
          'servers': {
            'bad': {
              'transport': 'stdio',
              'command': ['x'],
              'bogus': 1,
            },
          },
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects an override that lowers the default risk', () {
      expect(
        () => parseMcpServers({
          'servers': {
            'bad': {
              'transport': 'stdio',
              'command': ['x'],
              'tools': {
                'default_risk': 'destructive',
                'overrides': {'echo': 'read'},
              },
            },
          },
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('normalizeToolName', () {
    test('builds mcp__{server}_{tool} for short names', () {
      expect(normalizeToolName('issues', 'search'), 'mcp__issues_search');
    });

    test('lowercases and replaces invalid characters', () {
      expect(
        normalizeToolName('My-Server', 'Get User'),
        'mcp__my_server_get_user',
      );
    });

    test('hashes a name longer than 48 characters', () {
      final name = normalizeToolName('s', 'x' * 60);
      expect(name.length, 48);
      expect(name, matches(RegExp(r'_[0-9a-f]{8}$')));
    });
  });
}

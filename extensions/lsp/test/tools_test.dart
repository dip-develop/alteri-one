// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_ext_lsp/alteri_one_ext_lsp.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// A fake host that plays one LSP server and records file reads/writes.
final class _FakeLspHost implements HostClient {
  new({required this.respond});

  final Object? Function(Map<String, Object?> request) respond;
  final Map<String, _FakeProcess> _processes = <String, _FakeProcess>{};
  final Map<String, String> files = <String, String>{};
  final List<String> writes = <String>[];
  var _seq = 0;

  ProcessHandle get lastHandle => ProcessHandle(_processes.keys.last);

  _FakeProcess get last => _state(lastHandle);

  List<Map<String, Object?>> writtenFrames(ProcessHandle handle) =>
      _state(handle).writtenFrames();

  _FakeProcess _state(ProcessHandle handle) =>
      _processes[handle.id] ??
      (throw StateError('unknown process ${handle.id}'));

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
    final handle = ProcessHandle('fake-lsp-${_seq++}');
    _processes[handle.id] = _FakeProcess(respond);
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
  Future<String> read(String path) async => files[path] ?? '';

  @override
  Future<void> write(String path, String content) async {
    writes.add(path);
    files[path] = content;
  }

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

final class _FakeProcess {
  new(this.respond);

  final Object? Function(Map<String, Object?> request) respond;
  final List<int> stdin = <int>[];
  final List<ProcessRead> _stdout = <ProcessRead>[];
  var _answered = 0;
  final bool _eof = false;

  void writeStdout(List<int> bytes) => _stdout.add(ProcessRead(bytes, false));

  List<Map<String, Object?>> writtenFrames() {
    final frames = <Map<String, Object?>>[];
    final buffer = stdin;
    var index = 0;
    while (true) {
      final separator = _indexOf(buffer, index, const [13, 10, 13, 10]);
      if (separator < 0) break;
      final header = ascii.decode(buffer.sublist(index, separator));
      var length = -1;
      for (final line in header.split('\r\n')) {
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        if (line.substring(0, colon).trim().toLowerCase() == 'content-length') {
          length = int.tryParse(line.substring(colon + 1).trim()) ?? -1;
        }
      }
      if (length < 0) break;
      final bodyStart = separator + 4;
      if (buffer.length < bodyStart + length) break;
      final body = buffer.sublist(bodyStart, bodyStart + length);
      index = bodyStart + length;
      final decoded = jsonDecode(utf8.decode(body));
      if (decoded is Map<String, Object?>) frames.add(decoded);
    }
    return frames;
  }

  Future<ProcessRead> readStdout() async {
    if (_stdout.isNotEmpty) return _stdout.removeAt(0);
    if (_eof) return const ProcessRead(<int>[], true);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    return const ProcessRead(<int>[], false);
  }

  void writeStdin(List<int> data) {
    stdin.addAll(data);
    final frames = writtenFrames();
    for (var i = _answered; i < frames.length; i++) {
      _answered = i + 1;
      final response = respond(frames[i]);
      if (response is Map<String, Object?>) writeStdout(_frame(response));
    }
  }
}

List<int> _frame(Map<String, Object?> message) {
  final body = utf8.encode(jsonEncode(message));
  return <int>[
    ...ascii.encode('Content-Length: ${body.length}\r\n\r\n'),
    ...body,
  ];
}

int _indexOf(List<int> haystack, int start, List<int> needle) {
  final last = haystack.length - needle.length;
  for (var i = start; i <= last; i++) {
    var match = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        match = false;
        break;
      }
    }
    if (match) return i;
  }
  return -1;
}

/// An [ExtensionContext] that records registered tools and exposes [host].
final class _FakeContext implements ExtensionContext {
  new(this.host, {Object? lspBlock = defaultLspBlock, this._root = '/ws'})
    : _lsp = lspBlock;

  @override
  final HostClient host;

  final Object? _lsp;
  final String? _root;

  final Map<String, ToolSpec> specs = <String, ToolSpec>{};
  final Map<String, ToolHandler> tools = <String, ToolHandler>{};

  @override
  void tool(ToolSpec spec, ToolHandler handler) {
    specs[spec.name] = spec;
    tools[spec.name] = handler;
  }

  @override
  void observe(StateTopic topic, OnEvent handler) {}

  @override
  void provideMemoryBackend(MemoryBackendHandle backend) {}

  @override
  String? workspaceRoot() => _root;

  @override
  Object? config(String block) => block == 'lsp' ? _lsp : null;
}

const defaultLspBlock = <String, Object?>{
  'servers': <String, Object?>{
    'dart': <String, Object?>{
      'command': <String>['dart', 'language-server'],
      'languages': <String>['dart'],
      'root_markers': <String>['pubspec.yaml'],
      'permissions': <String>['process:dart'],
    },
  },
};

/// A responder that answers the LSP handshake and a fixed reply for [method].
Object? Function(Map<String, Object?>) _responder({
  required String method,
  required Object? result,
}) {
  return (request) {
    final m = request['method'];
    final id = request['id'];
    if (m == 'initialize') {
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'result': {'capabilities': <String, Object?>{}},
      };
    }
    if (m == 'shutdown') {
      return <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': null};
    }
    if (m == method && id != null) {
      return <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};
    }
    return null;
  };
}

void main() {
  LspExtension build(_FakeLspHost host, _FakeContext ctx) {
    final ext = LspExtension();
    ext.register(ctx);
    return ext;
  }

  group('tool registration', () {
    test(
      'registers the read-only tools and apply_edit with the right risk',
      () async {
        final host = _FakeLspHost(
          respond: _responder(method: 'x', result: null),
        );
        final ctx = _FakeContext(host);
        final ext = build(host, ctx);
        addTearDown(ext.close);

        expect(
          ctx.specs.keys,
          containsAll(<String>[
            'lsp__diagnostics',
            'lsp__definition',
            'lsp__references',
            'lsp__hover',
            'lsp__symbols',
            'lsp__rename_plan',
            'lsp__code_actions',
            'lsp__apply_edit',
          ]),
        );
        for (final name in [
          'lsp__diagnostics',
          'lsp__definition',
          'lsp__references',
          'lsp__hover',
          'lsp__symbols',
          'lsp__rename_plan',
          'lsp__code_actions',
        ]) {
          expect(ctx.specs[name]!.risk, Risk.read, reason: name);
          expect(ctx.specs[name]!.untrustedOutput, isTrue, reason: name);
        }
        expect(ctx.specs['lsp__apply_edit']!.risk, Risk.write);
      },
    );

    test('registers no tools when the lsp block is absent', () async {
      final host = _FakeLspHost(respond: _responder(method: 'x', result: null));
      final ctx = _FakeContext(host, lspBlock: null);
      final ext = LspExtension();
      ext.register(ctx);
      addTearDown(ext.close);

      expect(ctx.specs, isEmpty);
      expect(ctx.tools, isEmpty);
    });

    test('registers no tools when the servers block is empty', () async {
      final host = _FakeLspHost(respond: _responder(method: 'x', result: null));
      final ctx = _FakeContext(
        host,
        lspBlock: <String, Object?>{'servers': <String, Object?>{}},
      );
      final ext = LspExtension();
      ext.register(ctx);
      addTearDown(ext.close);

      expect(ctx.specs, isEmpty);
      expect(ctx.tools, isEmpty);
    });
  });

  group('workspace root', () {
    test('a tool call throws when the run has no workspace root', () async {
      final host = _FakeLspHost(respond: _responder(method: 'x', result: null));
      // A context whose workspaceRoot() is null (a chat run, or before any
      // run): the extension must fail closed rather than guess a root.
      final ctx = _FakeContext(host, root: null);
      final ext = LspExtension();
      ext.register(ctx);
      addTearDown(ext.close);

      expect(
        () => ctx.tools['lsp__definition']!({
          'path': '/ws/main.dart',
          'line': 0,
          'character': 0,
        }),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'no workspace root',
          ),
        ),
      );
    });
  });

  group('parseLspServers', () {
    test('throws when the servers value is not a map', () {
      expect(
        () => parseLspServers(<String, Object?>{'servers': 'nope'}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'lsp.servers must be a map',
          ),
        ),
      );
    });
  });

  group('read-only tools', () {
    test('lsp__definition maps input to textDocument/definition', () async {
      final location = {
        'uri': 'file:///ws/main.dart',
        'range': {
          'start': {'line': 0, 'character': 0},
          'end': {'line': 0, 'character': 4},
        },
      };
      final host = _FakeLspHost(
        respond: _responder(
          method: 'textDocument/definition',
          result: [location],
        ),
      );
      host.files['/ws/main.dart'] = 'void main() {}';
      final ctx = _FakeContext(host);
      final ext = build(host, ctx);
      addTearDown(ext.close);

      final output = await ctx.tools['lsp__definition']!({
        'path': '/ws/main.dart',
        'line': 0,
        'character': 0,
      });

      final out = output as Map<String, Object?>;
      expect(out['path'], '/ws/main.dart');
      final result = out['result'] as Map;
      expect(result['items'], [location]);
      final calls = host
          .writtenFrames(host.lastHandle)
          .where((f) => f['method'] == 'textDocument/definition')
          .toList();
      expect(calls, isNotEmpty);
    });

    test('lsp__diagnostics returns the cached diagnostics', () async {
      final diagnostic = {
        'range': {
          'start': {'line': 0, 'character': 0},
          'end': {'line': 0, 'character': 1},
        },
        'message': 'boom',
      };
      final host = _FakeLspHost(
        respond: (request) {
          final m = request['method'];
          final id = request['id'];
          if (m == 'initialize') {
            return <String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'result': {'capabilities': <String, Object?>{}},
            };
          }
          if (m == 'shutdown') {
            return <String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'result': null,
            };
          }
          return null;
        },
      );
      host.files['/ws/main.dart'] = 'var x = ;';
      final ctx = _FakeContext(host);
      final ext = build(host, ctx);
      addTearDown(ext.close);

      // Push diagnostics after didOpen is written.
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 5), () {
          host.last.writeStdout(
            _frame({
              'jsonrpc': '2.0',
              'method': 'textDocument/publishDiagnostics',
              'params': {
                'uri': 'file:///ws/main.dart',
                'diagnostics': [diagnostic],
              },
            }),
          );
        }),
      );

      final output = await ctx.tools['lsp__diagnostics']!({
        'path': '/ws/main.dart',
      });

      final out = output as Map<String, Object?>;
      expect(out['diagnostics'], [diagnostic]);
    });

    test('lsp__symbols without a path uses workspace/symbol', () async {
      final symbol = {'name': 'main', 'kind': 12};
      final host = _FakeLspHost(
        respond: _responder(method: 'workspace/symbol', result: [symbol]),
      );
      final ctx = _FakeContext(host);
      final ext = build(host, ctx);
      addTearDown(ext.close);

      final output = await ctx.tools['lsp__symbols']!({'query': 'main'});

      final out = output as Map<String, Object?>;
      expect((out['symbols'] as Map)['items'], [symbol]);
    });
  });

  group('plan tools', () {
    test('lsp__rename_plan returns a plan_id and changes nothing', () async {
      final edit = {
        'changes': {
          'file:///ws/main.dart': [
            {
              'range': {
                'start': {'line': 0, 'character': 0},
                'end': {'line': 0, 'character': 4},
              },
              'newText': 'foo',
            },
          ],
        },
      };
      final host = _FakeLspHost(
        respond: _responder(method: 'textDocument/rename', result: edit),
      );
      host.files['/ws/main.dart'] = 'void main() {}';
      final ctx = _FakeContext(host);
      final ext = build(host, ctx);
      addTearDown(ext.close);

      final output = await ctx.tools['lsp__rename_plan']!({
        'path': '/ws/main.dart',
        'line': 0,
        'character': 0,
        'newName': 'foo',
      });

      final out = output as Map<String, Object?>;
      expect(out['plan_id'], isA<String>());
      expect(out['files'], ['/ws/main.dart']);
      // The plan tool must not write anything.
      expect(host.writes, isEmpty);
    });

    test('lsp__code_actions returns a plan_id and applies nothing', () async {
      final action = {
        'title': 'Fix',
        'edit': {
          'changes': {
            'file:///ws/main.dart': [
              {
                'range': {
                  'start': {'line': 0, 'character': 0},
                  'end': {'line': 0, 'character': 1},
                },
                'newText': 'x',
              },
            ],
          },
        },
      };
      final host = _FakeLspHost(
        respond: _responder(
          method: 'textDocument/codeAction',
          result: [action],
        ),
      );
      host.files['/ws/main.dart'] = 'var x = ;';
      final ctx = _FakeContext(host);
      final ext = build(host, ctx);
      addTearDown(ext.close);

      final output = await ctx.tools['lsp__code_actions']!({
        'path': '/ws/main.dart',
        'start': {'line': 0, 'character': 0},
        'end': {'line': 0, 'character': 1},
      });

      final out = output as Map<String, Object?>;
      expect(out['plan_id'], isA<String>());
      expect(out['files'], ['/ws/main.dart']);
      expect(host.writes, isEmpty);
    });
  });
}

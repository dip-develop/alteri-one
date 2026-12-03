// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_ext_lsp/alteri_one_ext_lsp.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// A fake host that plays one LSP server and records the order of reads and
/// writes so a test can prove a checkpoint (a read) precedes the first write.
final class _FakeLspHost implements HostClient {
  new({required this.respond});

  final Object? Function(Map<String, Object?> request) respond;
  final Map<String, _FakeProcess> _processes = <String, _FakeProcess>{};
  final Map<String, String> files = <String, String>{};
  final List<String> events = <String>[];
  var _seq = 0;

  ProcessHandle get lastHandle => ProcessHandle(_processes.keys.last);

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
  Future<String> read(String path) async {
    events.add('read:$path');
    return files[path] ?? '';
  }

  @override
  Future<void> write(String path, String content) async {
    events.add('write:$path');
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
  String? workspaceRoot() => '/ws';

  @override
  Object? config(String block) => block == 'lsp' ? _lspBlock : null;
}

const _lspBlock = <String, Object?>{
  'servers': <String, Object?>{
    'dart': <String, Object?>{
      'command': <String>['dart', 'language-server'],
      'languages': <String>['dart'],
      'root_markers': <String>['pubspec.yaml'],
      'permissions': <String>['process:dart'],
    },
  },
};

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
  Future<String> planRename(
    _FakeLspHost host,
    _FakeContext ctx,
    Map<String, Object?> edit,
  ) async {
    final output = await ctx.tools['lsp__rename_plan']!({
      'path': '/ws/main.dart',
      'line': 0,
      'character': 0,
      'newName': 'foo',
    });
    return (output as Map)['plan_id'] as String;
  }

  LspExtension build(_FakeLspHost host, _FakeContext ctx) {
    final ext = LspExtension();
    ext.register(ctx);
    return ext;
  }

  group('lsp__apply_edit', () {
    test('applies a stored plan by plan_id', () async {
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

      final planId = await planRename(host, ctx, edit);
      final output = await ctx.tools['lsp__apply_edit']!({'plan_id': planId});

      final out = output as Map<String, Object?>;
      expect(out['applied'], ['/ws/main.dart']);
      // The edit replaced the first 4 characters (void) with foo.
      expect(host.files['/ws/main.dart'], 'foo main() {}');
    });

    test('rejects a stale plan whose file changed', () async {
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

      final planId = await planRename(host, ctx, edit);
      // Change the file after the plan was created.
      host.files['/ws/main.dart'] = 'int x = 0;';

      await expectLater(
        ctx.tools['lsp__apply_edit']!({'plan_id': planId}),
        throwsA(
          isA<StateError>().having((e) => '$e', 'message', contains('stale')),
        ),
      );
      // The stale plan must not write.
      expect(host.events.where((e) => e.startsWith('write:')), isEmpty);
    });

    test('rejects an edit outside the workspace root', () async {
      final edit = {
        'changes': {
          'file:///etc/passwd': [
            {
              'range': {
                'start': {'line': 0, 'character': 0},
                'end': {'line': 0, 'character': 1},
              },
              'newText': 'x',
            },
          ],
        },
      };
      final host = _FakeLspHost(
        respond: _responder(method: 'textDocument/rename', result: edit),
      );
      host.files['/etc/passwd'] = 'root';
      final ctx = _FakeContext(host);
      final ext = build(host, ctx);
      addTearDown(ext.close);

      final planId = await planRename(host, ctx, edit);

      await expectLater(
        ctx.tools['lsp__apply_edit']!({'plan_id': planId}),
        throwsA(
          isA<StateError>().having(
            (e) => '$e',
            'message',
            contains('outside workspace root'),
          ),
        ),
      );
      expect(host.events.where((e) => e.startsWith('write:')), isEmpty);
    });

    test('rejects a plan whose path escapes the root via ..', () async {
      final edit = {
        'changes': {
          'file:///ws/../etc/passwd': [
            {
              'range': {
                'start': {'line': 0, 'character': 0},
                'end': {'line': 0, 'character': 1},
              },
              'newText': 'x',
            },
          ],
        },
      };
      final host = _FakeLspHost(
        respond: _responder(method: 'textDocument/rename', result: edit),
      );
      host.files['/etc/passwd'] = 'root';
      final ctx = _FakeContext(host);
      final ext = build(host, ctx);
      addTearDown(ext.close);

      final planId = await planRename(host, ctx, edit);
      // Clear the plan-phase events so only the apply phase remains.
      host.events.clear();

      await expectLater(
        ctx.tools['lsp__apply_edit']!({'plan_id': planId}),
        throwsA(
          isA<StateError>().having(
            (e) => '$e',
            'message',
            contains('outside workspace root'),
          ),
        ),
      );
      // The root gate runs before any read or write of the out-of-root file.
      expect(host.events, isEmpty);
    });

    test('a checkpoint (a read) is flushed before the first write', () async {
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

      final planId = await planRename(host, ctx, edit);
      // Clear the events from the plan phase so only the apply phase remains.
      host.events.clear();

      await ctx.tools['lsp__apply_edit']!({'plan_id': planId});

      final firstWrite = host.events.indexWhere((e) => e.startsWith('write:'));
      expect(firstWrite, isNonNegative);
      // A read of the same file (the checkpoint capture) precedes the write.
      final readBefore = host.events
          .take(firstWrite)
          .any((e) => e == 'read:/ws/main.dart');
      expect(
        readBefore,
        isTrue,
        reason: 'a checkpoint read must precede write',
      );
    });
  });
}

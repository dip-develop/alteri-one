// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_ext_lsp/src/lifecycle.dart';
import 'package:alteri_one_ext_lsp/src/server_config.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// A fake host that plays one LSP server over the process-call surface.
///
/// It decodes the `Content-Length`-framed JSON-RPC messages the client writes to
/// stdin and enqueues the server's replies on stdout. [respond] decides each
/// reply; returning `null` means "no response" (a notification). [onClose] can
/// be used to simulate a crash by closing stdout.
final class _FakeLspHost implements HostClient {
  new({required this.respond, this.onStart});

  final Object? Function(Map<String, Object?> request) respond;
  final void Function(_FakeProcess process)? onStart;

  final Map<String, _FakeProcess> _processes = <String, _FakeProcess>{};
  final List<String> reads = <String>[];
  final Map<String, String> files = <String, String>{};
  final List<String> kills = <String>[];
  var _seq = 0;

  _FakeProcess _state(ProcessHandle handle) =>
      _processes[handle.id] ??
      (throw StateError('unknown process ${handle.id}'));

  ProcessHandle get lastHandle => ProcessHandle(_processes.keys.last);

  List<Map<String, Object?>> writtenFrames(ProcessHandle handle) =>
      _state(handle).writtenFrames();

  Future<void> waitForWritten(ProcessHandle handle, int count) =>
      _state(handle).waitForWritten(count);

  _FakeProcess get last => _state(lastHandle);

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
    final process = _FakeProcess(respond);
    _processes[handle.id] = process;
    onStart?.call(process);
    return handle;
  }

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) async => const ProcessRead(<int>[], true);

  @override
  Future<void> processKill(ProcessHandle handle) async {
    kills.add(handle.id);
  }

  @override
  Future<String> read(String path) async {
    reads.add(path);
    return files[path] ?? '';
  }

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

/// The per-process state of one fake LSP child.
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
    final frames = writtenFrames();
    for (var i = _answered; i < frames.length; i++) {
      _answered = i + 1;
      final response = respond(frames[i]);
      if (response is Map<String, Object?>) writeStdout(_frame(response));
    }
    _notify();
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

/// A responder that answers `initialize` with the given [positionEncoding] and
/// [diagnosticProvider] capabilities, answers `shutdown`, and no-ops the rest.
Object? Function(Map<String, Object?>) _initResponder({
  String? positionEncoding,
  bool diagnosticProvider = false,
}) {
  return (request) {
    final method = request['method'];
    if (method == 'shutdown') {
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': request['id'],
        'result': null,
      };
    }
    if (method != 'initialize') return null;
    final caps = <String, Object?>{
      'textDocumentSync': {'openClose': true, 'change': 2},
    };
    if (positionEncoding != null) caps['positionEncoding'] = positionEncoding;
    if (diagnosticProvider) caps['diagnosticProvider'] = <String, Object?>{};
    return <String, Object?>{
      'jsonrpc': '2.0',
      'id': request['id'],
      'result': {'capabilities': caps},
    };
  };
}

const _config = LspServerConfig(
  id: 'dart',
  command: ['dart', 'language-server'],
  languages: ['dart'],
);

void main() {
  group('LspServer handshake', () {
    test('initialize/initialized with rootUri and UTF-16 default', () async {
      final host = _FakeLspHost(respond: _initResponder());
      final server = LspServer(config: _config, host: host, root: '/ws');
      addTearDown(server.shutdown);

      await server.ensureStarted();

      final frames = host.writtenFrames(host.lastHandle);
      final init = frames.firstWhere((f) => f['method'] == 'initialize');
      final params = init['params'] as Map;
      expect(params['rootUri'], 'file:///ws');
      expect(server.encoding, LspPositionEncoding.utf16);
      expect(
        frames.any((f) => f['method'] == 'initialized'),
        isTrue,
        reason: 'initialized notification must follow initialize',
      );
      expect(server.state, LspServerState.running);
    });

    test('negotiates UTF-8 when the server advertises it', () async {
      final host = _FakeLspHost(
        respond: _initResponder(positionEncoding: 'utf-8'),
      );
      final server = LspServer(config: _config, host: host, root: '/ws');
      addTearDown(server.shutdown);

      await server.ensureStarted();

      expect(server.encoding, LspPositionEncoding.utf8);
    });

    test(
      'detects pull diagnostics when diagnosticProvider is advertised',
      () async {
        final host = _FakeLspHost(
          respond: _initResponder(diagnosticProvider: true),
        );
        final server = LspServer(config: _config, host: host, root: '/ws');
        addTearDown(server.shutdown);

        await server.ensureStarted();

        expect(server.pullDiagnostics, isTrue);
      },
    );
  });

  group('LspServer document sync', () {
    test(
      'didOpen on first access, didChange full text after a write',
      () async {
        final host = _FakeLspHost(respond: _initResponder());
        host.files['/ws/main.dart'] = 'void main() {}';
        final server = LspServer(config: _config, host: host, root: '/ws');
        addTearDown(server.shutdown);
        await server.ensureStarted();

        await server.syncDocument('/ws/main.dart');
        host.files['/ws/main.dart'] = 'void main() { print(1); }';
        await server.syncDocument('/ws/main.dart');

        final frames = host.writtenFrames(host.lastHandle);
        final open = frames.firstWhere(
          (f) => f['method'] == 'textDocument/didOpen',
        );
        final openDoc = (open['params'] as Map)['textDocument'] as Map;
        expect(openDoc['text'], 'void main() {}');
        expect(openDoc['version'], 1);

        final change = frames.firstWhere(
          (f) => f['method'] == 'textDocument/didChange',
        );
        final changeParams = change['params'] as Map;
        expect(changeParams['textDocument'], {
          'uri': 'file:///ws/main.dart',
          'version': 2,
        });
        final changes = (changeParams['contentChanges'] as List)
            .cast<Map<String, Object?>>();
        expect(changes.single['text'], 'void main() { print(1); }');
        // Disk is read on every sync.
        expect(host.reads, contains('/ws/main.dart'));
      },
    );

    test('didClose at run end closes every open document', () async {
      final host = _FakeLspHost(respond: _initResponder());
      host.files['/ws/a.dart'] = 'a';
      host.files['/ws/b.dart'] = 'b';
      final server = LspServer(config: _config, host: host, root: '/ws');
      await server.ensureStarted();
      await server.syncDocument('/ws/a.dart');
      await server.syncDocument('/ws/b.dart');

      await server.closeAllDocuments();

      final frames = host.writtenFrames(host.lastHandle);
      final closed = frames
          .where((f) => f['method'] == 'textDocument/didClose')
          .map((f) => ((f['params'] as Map)['textDocument'] as Map)['uri'])
          .toList();
      expect(closed, containsAll(['file:///ws/a.dart', 'file:///ws/b.dart']));
    });
  });

  group('LspServer shutdown', () {
    test('shutdown then exit, then the process is killed', () async {
      final host = _FakeLspHost(
        respond: (request) {
          if (request['method'] == 'initialize') {
            return <String, Object?>{
              'jsonrpc': '2.0',
              'id': request['id'],
              'result': {'capabilities': <String, Object?>{}},
            };
          }
          if (request['method'] == 'shutdown') {
            return <String, Object?>{
              'jsonrpc': '2.0',
              'id': request['id'],
              'result': null,
            };
          }
          return null;
        },
      );
      final server = LspServer(config: _config, host: host, root: '/ws');
      await server.ensureStarted();
      final handle = host.lastHandle;

      await server.shutdown();

      final frames = host.writtenFrames(handle);
      expect(frames.any((f) => f['method'] == 'shutdown'), isTrue);
      expect(frames.any((f) => f['method'] == 'exit'), isTrue);
      expect(host.kills, contains(handle.id));
      expect(server.state, LspServerState.idle);
    });
  });

  group('LspServer idle shutdown', () {
    test('an idle server shuts itself down after idle_shutdown', () async {
      final host = _FakeLspHost(respond: _initResponder());
      final server = LspServer(
        config: const LspServerConfig(
          id: 'dart',
          command: ['dart', 'language-server'],
          idleShutdown: Duration(milliseconds: 20),
        ),
        host: host,
        root: '/ws',
      );
      await server.ensureStarted();
      expect(server.state, LspServerState.running);

      // Wait past the idle window; the server must reach idle on its own.
      await _waitUntil(() => server.state == LspServerState.idle);
    });
  });

  group('LspServer pull diagnostics', () {
    test('returns items from a pull-only server', () async {
      final host = _FakeLspHost(
        respond: (request) {
          final method = request['method'];
          if (method == 'initialize') {
            return <String, Object?>{
              'jsonrpc': '2.0',
              'id': request['id'],
              'result': {
                'capabilities': {'diagnosticProvider': <String, Object?>{}},
              },
            };
          }
          if (method == 'textDocument/diagnostic') {
            return <String, Object?>{
              'jsonrpc': '2.0',
              'id': request['id'],
              'result': {
                'kind': 'full',
                'items': [
                  {'severity': 1, 'message': 'boom'},
                ],
              },
            };
          }
          if (method == 'shutdown') {
            return <String, Object?>{
              'jsonrpc': '2.0',
              'id': request['id'],
              'result': null,
            };
          }
          return null;
        },
      );
      final server = LspServer(config: _config, host: host, root: '/ws');
      addTearDown(server.shutdown);
      // A real call syncs the document first, which starts and negotiates.
      await server.ensureStarted();

      final diagnostics = await server.awaitDiagnostics('/ws/main.dart');

      expect(diagnostics, hasLength(1));
      expect(diagnostics.single['message'], 'boom');
      // The pull result is cached, so a later read sees it too.
      expect(server.diagnosticsFor('/ws/main.dart'), hasLength(1));
    });
  });

  group('LspServer crash backoff', () {
    test('three consecutive crashes move the server to stopped', () async {
      final states = <LspServerState>[];
      _FakeProcess? process;
      final host = _FakeLspHost(
        respond: _initResponder(),
        onStart: (p) => process = p,
      );
      final server = LspServer(
        config: _config,
        host: host,
        root: '/ws',
        backoffBase: const Duration(milliseconds: 5),
        onState: (_, state) {
          states.add(state);
          if (state == LspServerState.running) {
            // Crash the freshly started server by closing its stdout.
            process?.closeStdout();
          }
        },
      );

      await server.ensureStarted();
      await _waitUntil(() => server.state == LspServerState.stopped);

      expect(states.last, LspServerState.stopped);
      // The server does not restart after it is stopped.
      final killsBefore = host.kills.length;
      await expectLater(server.ensureStarted(), throwsA(isA<StateError>()));
      expect(host.kills.length, killsBefore);
    });
  });
}

/// Polls [predicate] until it is true or a short deadline passes.
Future<void> _waitUntil(bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('condition not met in time');
    }
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

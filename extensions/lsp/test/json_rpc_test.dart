// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_ext_lsp/src/json_rpc.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// A fake host process the JSON-RPC client drives.
///
/// It implements [HostClient] but only the process methods are functional; the
/// rest throw so an accidental use is caught. Stdout is a queue of byte chunks
/// the test fills; stdin writes are captured so the test can correlate.
final class _FakeProcess implements HostClient {
  final ProcessHandle handle = const ProcessHandle('fake-1');
  final List<int> stdin = <int>[];
  final List<ProcessRead> _stdout = <ProcessRead>[];
  final List<void Function()> _waiters = <void Function()>[];
  var _eof = false;

  /// Enqueues raw bytes as one stdout chunk.
  void writeStdout(List<int> bytes) {
    _stdout.add(ProcessRead(bytes, false));
    _notify();
  }

  /// Signals end of stdout.
  void closeStdout() {
    _eof = true;
    _notify();
  }

  /// Decodes every complete frame written to stdin so far.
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

  /// Waits until at least [count] frames have been written to stdin.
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

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) async {
    if (_stdout.isNotEmpty) {
      return _stdout.removeAt(0);
    }
    if (_eof) return const ProcessRead(<int>[], true);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    return const ProcessRead(<int>[], false);
  }

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) async {
    stdin.addAll(data);
    _notify();
  }

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) async => handle;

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

/// Encodes one JSON-RPC message as a `Content-Length`-framed byte chunk.
List<int> _frame(Map<String, Object?> message, {String? contentType}) {
  final body = utf8.encode(jsonEncode(message));
  final header = StringBuffer('Content-Length: ${body.length}\r\n');
  if (contentType != null) {
    header.write('Content-Type: $contentType\r\n');
  }
  header.write('\r\n');
  return <int>[...ascii.encode(header.toString()), ...body];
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

void main() {
  group('JsonRpcClient framing', () {
    test('round-trips a request with Content-Length framing', () async {
      final process = _FakeProcess();
      final client = JsonRpcClient(host: process, process: process.handle);
      addTearDown(client.dispose);

      final future = client.request('initialize', <String, Object?>{'a': 1});
      await process.waitForWritten(1);

      final frame = process.writtenFrames().single;
      expect(frame['jsonrpc'], '2.0');
      expect(frame['method'], 'initialize');
      expect(frame['id'], isA<int>());
      expect(frame['params'], {'a': 1});

      final id = frame['id']! as int;
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'ok': true},
        }),
      );
      expect(await future, {'ok': true});
    });

    test('tolerates a Content-Type header on the response', () async {
      final process = _FakeProcess();
      final client = JsonRpcClient(host: process, process: process.handle);
      addTearDown(client.dispose);

      final future = client.request('shutdown', const <String, Object?>{});
      await process.waitForWritten(1);
      final id = process.writtenFrames().single['id']! as int;
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'result': null,
        }, contentType: 'application/vscode-jsonrpc; charset=utf-8'),
      );
      expect(await future, <String, Object?>{});
    });

    test('correlates two concurrent responses by id', () async {
      final process = _FakeProcess();
      final client = JsonRpcClient(host: process, process: process.handle);
      addTearDown(client.dispose);

      final a = client.request('a', const <String, Object?>{});
      final b = client.request('b', const <String, Object?>{});
      await process.waitForWritten(2);
      final frames = process.writtenFrames();
      final idA = frames.firstWhere((f) => f['method'] == 'a')['id']! as int;
      final idB = frames.firstWhere((f) => f['method'] == 'b')['id']! as int;

      // Reply out of order: B first, then A.
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': idB,
          'result': {'who': 'B'},
        }),
      );
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': idA,
          'result': {'who': 'A'},
        }),
      );
      expect(await a, {'who': 'A'});
      expect(await b, {'who': 'B'});
    });

    test('a server request with a colliding id does not complete the client request', () async {
      final process = _FakeProcess();
      final client = JsonRpcClient(host: process, process: process.handle);
      addTearDown(client.dispose);

      final future = client.request('initialize', const <String, Object?>{});
      await process.waitForWritten(1);
      final id = process.writtenFrames().single['id']! as int;

      var completed = false;
      unawaited(
        future.then((_) => completed = true, onError: (_) => completed = true),
      );

      // A server-initiated request (id + method) whose id collides with the
      // pending client id must be ignored, not treated as the response.
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'method': 'workspace/configuration',
          'params': const <String, Object?>{'items': <Object?>[]},
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(completed, isFalse);

      // The real response still completes the request with its own result.
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'ok': true},
        }),
      );
      expect(await future, {'ok': true});
    });

    test('a server error object throws JsonRpcException', () async {
      final process = _FakeProcess();
      final client = JsonRpcClient(host: process, process: process.handle);
      addTearDown(client.dispose);

      final future = client.request('textDocument/hover', const {});
      await process.waitForWritten(1);
      final id = process.writtenFrames().single['id']! as int;
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32601, 'message': 'method not found'},
        }),
      );
      await expectLater(
        future,
        throwsA(isA<JsonRpcException>().having((e) => e.code, 'code', -32601)),
      );
    });
  });

  group('JsonRpcClient notifications', () {
    test('notify sends a message without an id', () async {
      final process = _FakeProcess();
      final client = JsonRpcClient(host: process, process: process.handle);
      addTearDown(client.dispose);

      await client.notify('initialized', const <String, Object?>{});
      final frame = process.writtenFrames().single;
      expect(frame['method'], 'initialized');
      expect(frame.containsKey('id'), isFalse);
    });

    test('cancelRequest sends \$/cancelRequest with the id', () async {
      final process = _FakeProcess();
      final client = JsonRpcClient(host: process, process: process.handle);
      addTearDown(client.dispose);

      await client.cancelRequest(7);
      final frame = process.writtenFrames().single;
      expect(frame['method'], '\$/cancelRequest');
      expect(frame['params'], {'id': 7});
    });

    test('\$/progress is surfaced to the sink', () async {
      final process = _FakeProcess();
      final received = <Map<String, Object?>>[];
      final client = JsonRpcClient(
        host: process,
        process: process.handle,
        onProgress: received.add,
      );
      addTearDown(client.dispose);

      // Start the pump with a notification, then push a progress message.
      await client.notify('initialized', const <String, Object?>{});
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'method': '\$/progress',
          'params': {
            'token': 't1',
            'value': {'kind': 'begin'},
          },
        }),
      );

      await _waitUntil(() => received.isNotEmpty);
      expect(received.single['token'], 't1');
    });
  });

  group('JsonRpcClient malformed input', () {
    test('a frame with no Content-Length is reported and skipped', () async {
      final process = _FakeProcess();
      final errors = <String>[];
      final client = JsonRpcClient(
        host: process,
        process: process.handle,
        onError: errors.add,
      );
      addTearDown(client.dispose);

      final future = client.request('ping', const <String, Object?>{});
      await process.waitForWritten(1);
      final id = process.writtenFrames().single['id']! as int;

      // A header block without Content-Length, then a valid response.
      process.writeStdout(<int>[...ascii.encode('X-Unknown: 1\r\n\r\n')]);
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'pong': true},
        }),
      );

      expect(await future, {'pong': true});
      await _waitUntil(() => errors.isNotEmpty);
      expect(errors.single, contains('Content-Length'));
    });

    test('a non-JSON body is reported and skipped', () async {
      final process = _FakeProcess();
      final errors = <String>[];
      final client = JsonRpcClient(
        host: process,
        process: process.handle,
        onError: errors.add,
      );
      addTearDown(client.dispose);

      final future = client.request('ping', const <String, Object?>{});
      await process.waitForWritten(1);
      final id = process.writtenFrames().single['id']! as int;

      final bogus = utf8.encode('not json');
      process.writeStdout(<int>[
        ...ascii.encode('Content-Length: ${bogus.length}\r\n\r\n'),
        ...bogus,
      ]);
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'pong': true},
        }),
      );

      expect(await future, {'pong': true});
      await _waitUntil(() => errors.isNotEmpty);
      expect(errors.single, contains('malformed body'));
    });

    test('a late response after timeout is silently dropped', () async {
      final process = _FakeProcess();
      final errors = <String>[];
      final client = JsonRpcClient(
        host: process,
        process: process.handle,
        onError: errors.add,
      );
      addTearDown(client.dispose);

      final future = client.request(
        'slow',
        const <String, Object?>{},
        timeout: const Duration(milliseconds: 10),
      );
      await process.waitForWritten(1);
      final id = process.writtenFrames().single['id']! as int;

      await expectLater(future, throwsA(isA<TimeoutException>()));

      // The response arrives after the pending id was removed by the timeout.
      process.writeStdout(
        _frame({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'late': true},
        }),
      );

      // Give the pump time to dispatch the late frame; it must not be reported.
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(errors, isEmpty);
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

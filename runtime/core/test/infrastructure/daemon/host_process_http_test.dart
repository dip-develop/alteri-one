// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `dart:io`-backed [DaemonHostProcess] and [DaemonHostHttpClient]
/// (ADR-0033): a real child process round-trips stdin/stdout, and a real local
/// HTTP server round-trips a streamed body with a Content-Length header.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('DaemonHostProcess', () {
    test('starts a process, reads stdout, and kills it', () async {
      final seam = DaemonHostProcess();
      addTearDown(seam.close);

      // `dart --version` writes the SDK version to stdout.
      final handle = await seam.start([
        Platform.resolvedExecutable,
        '--version',
      ]);

      final read = await _readUntilEof(seam, handle);
      final text = utf8.decode(read);
      expect(text, contains('Dart'));

      await seam.kill(handle);
    });

    test('an empty non-eof read yields no data and eof false', () async {
      final seam = DaemonHostProcess();
      addTearDown(seam.close);

      // `sleep` produces no output for a moment; the first read is empty.
      final handle = await seam.start(const ['sleep', '5']);
      final first = await seam.readStdout(handle, maxBytes: 16);
      expect(first.data, isEmpty);
      expect(first.eof, isFalse);

      await seam.kill(handle);
    });

    test('concurrent stdin writes are serialized without error', () async {
      final seam = DaemonHostProcess();
      addTearDown(seam.close);

      // `cat` echoes stdin to stdout; concurrent writes must not overlap the
      // add/flush window on the shared IOSink (Bad state: StreamSink is bound).
      final handle = await seam.start(const ['cat']);
      final chunkSize = 4;
      final chunkCount = 32;
      final expected = <int>[
        for (var i = 0; i < chunkCount; i++)
          for (var j = 0; j < chunkSize; j++) i,
      ];

      await Future.wait(
        List.generate(
          chunkCount,
          (i) => seam.writeStdin(handle, List.filled(chunkSize, i)),
        ),
      );

      final collected = <int>[];
      for (var i = 0; i < 500 && collected.length < expected.length; i++) {
        final chunk = await seam.readStdout(handle, maxBytes: 7);
        collected.addAll(chunk.data);
        if (chunk.eof) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect(collected.length, expected.length);
      expect(collected..sort(), expected..sort());

      await seam.kill(handle);
    });
  });

  group('DaemonHostHttpClient', () {
    test('non-stream request buffers the full body with headers', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response
          ..statusCode = 200
          ..headers.set('content-length', '5')
          ..add(const [104, 101, 108, 108, 111]);
        await request.response.close();
      });

      final seam = DaemonHostHttpClient();
      addTearDown(seam.closeAll);
      final uri = Uri.parse('http://127.0.0.1:${server.port}/hello');

      final opened = await seam.request('GET', uri);
      expect(opened.response.status, 200);
      expect(opened.response.headers['content-length'], '5');

      final body = await seam.readBody(opened.handle);
      expect(body.data, [104, 101, 108, 108, 111]);
      expect(body.eof, isTrue);

      await seam.close(opened.handle);
    });

    test('stream request returns after headers and drains with eof', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response
          ..statusCode = 200
          ..headers.set('content-length', '10');
        request.response.add(const [1, 2, 3, 4, 5]);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        request.response.add(const [6, 7, 8, 9, 10]);
        await request.response.close();
      });

      final seam = DaemonHostHttpClient();
      addTearDown(seam.closeAll);
      final uri = Uri.parse('http://127.0.0.1:${server.port}/stream');

      final opened = await seam.request('GET', uri, stream: true);

      // Drain until eof, accumulating the body.
      final collected = <int>[];
      HostHttpRead chunk;
      for (var i = 0; i < 500; i++) {
        chunk = await seam.readBody(opened.handle, maxBytes: 4);
        collected.addAll(chunk.data);
        if (chunk.eof) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(collected, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);

      await seam.close(opened.handle);
    });
  });
}

/// Drains [handle]'s stdout until eof, bounded so a hung process fails the test.
Future<List<int>> _readUntilEof(
  DaemonHostProcess seam,
  HostProcessHandle handle,
) async {
  final collected = <int>[];
  for (var i = 0; i < 200; i++) {
    final chunk = await seam.readStdout(handle, maxBytes: 64);
    collected.addAll(chunk.data);
    if (chunk.eof) break;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return collected;
}

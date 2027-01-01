// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_provider_api/alteri_one_provider_api.dart';
import 'package:alteri_one_provider_llama_cpp/alteri_one_provider_llama_cpp.dart';
import 'package:test/test.dart';

/// A minimal llama-server-compatible HTTP server for the probe tests.
class _FakeServer {
  new(this._handler);

  final Future<({int status, String body})> Function(String path) _handler;

  /// The body of the last chat completion request, for wire assertions.
  String? lastChatBody;

  late final HttpServer _server;

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}/v1');

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      if (request.uri.path == '/v1/chat/completions') {
        lastChatBody = await utf8.decodeStream(request);
      } else {
        await request.drain<void>();
      }
      final response = await _handler(request.uri.path);
      request.response
        ..statusCode = response.status
        ..headers.contentType = ContentType.json
        ..write(response.body);
      await request.response.close();
    });
  }

  Future<void> close() => _server.close(force: true);
}

void main() {
  group('LlamaCppProvider.probe', () {
    test('ready server reports context tokens and native tools', () async {
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (
              status: 200,
              body:
                  '{"default_generation_settings":{"n_ctx":8192},'
                  '"chat_template_caps":["tools"]}',
            );
          case '/v1/models':
            return (
              status: 200,
              body: '{"data":[{"id":"local","meta":{"n_ctx_train":4096}}]}',
            );
          case '/v1/chat/completions':
            return (
              status: 200,
              body:
                  '{"choices":[{"message":{"role":"assistant",'
                  '"content":"{\\"ok\\":true}","tool_calls":[{"id":"c1",'
                  '"type":"function","function":{"name":"get_time",'
                  '"arguments":"{}"}}]}}]}',
            );
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      final capabilities = await provider.probe({
        'base_url': server.base.toString(),
      });

      expect(capabilities.nativeTools, isTrue);
      expect(capabilities.contextTokens, 8192);
      expect(capabilities.parallelToolCalls, isFalse);
      expect(capabilities.constrainedOutput, isTrue);
    });

    test('the constrained-output probe carries a JSON Schema', () async {
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (status: 200, body: '{"default_generation_settings":{}}');
          case '/v1/chat/completions':
            return (
              status: 200,
              body:
                  '{"choices":[{"message":{"role":"assistant",'
                  '"content":"{\\"ok\\":true}"}}]}',
            );
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      await provider.probe({'base_url': server.base.toString()});

      final body = jsonDecode(server.lastChatBody!) as Map<String, Object?>;
      final responseFormat = body['response_format'] as Map<String, Object?>;
      expect(responseFormat['type'], 'json_schema');
      final jsonSchema = responseFormat['json_schema'] as Map<String, Object?>;
      expect(jsonSchema['name'], isA<String>());
      expect(jsonSchema['schema'], isA<Map<Object?, Object?>>());
    });

    test('an HTTP error on the constrained probe reports false', () async {
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (status: 200, body: '{"default_generation_settings":{}}');
          case '/v1/chat/completions':
            return (status: 500, body: '{"error":"boom"}');
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      final capabilities = await provider.probe({
        'base_url': server.base.toString(),
      });
      expect(capabilities.constrainedOutput, isFalse);
    });

    test('an unparseable JSON reply reports constrainedOutput false', () async {
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (status: 200, body: '{"default_generation_settings":{}}');
          case '/v1/chat/completions':
            return (
              status: 200,
              body: '{"choices":[{"message":{"content":"not json"}}]}',
            );
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      final capabilities = await provider.probe({
        'base_url': server.base.toString(),
      });
      expect(capabilities.constrainedOutput, isFalse);
    });

    test(
      'loading on 200 with status loading raises LlmUnavailable(200)',
      () async {
        final server = _FakeServer((path) async {
          if (path == '/health') {
            return (status: 200, body: '{"status":"loading"}');
          }
          return (status: 404, body: '{}');
        });
        await server.start();
        addTearDown(server.close);

        const provider = LlamaCppProvider();
        expect(
          () => provider.probe({'base_url': server.base.toString()}),
          throwsA(isA<LlmUnavailable>().having((e) => e.status, 'status', 200)),
        );
      },
    );

    test('loading on 503 raises LlmUnavailable(503)', () async {
      final server = _FakeServer((path) async {
        if (path == '/health') return (status: 503, body: 'loading');
        return (status: 404, body: '{}');
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      expect(
        () => provider.probe({'base_url': server.base.toString()}),
        throwsA(isA<LlmUnavailable>().having((e) => e.status, 'status', 503)),
      );
    });

    test('no tool call in the probe reply reports nativeTools false', () async {
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (status: 200, body: '{"default_generation_settings":{}}');
          case '/v1/chat/completions':
            return (
              status: 200,
              body:
                  '{"choices":[{"message":{"role":"assistant",'
                  '"content":"done"}}]}',
            );
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      final capabilities = await provider.probe({
        'base_url': server.base.toString(),
      });
      expect(capabilities.nativeTools, isFalse);
    });

    test('explicit native_tools false skips the tool probe', () async {
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (status: 200, body: '{}');
          case '/v1/models':
            return (status: 200, body: '{"data":[]}');
          case '/v1/chat/completions':
            // A tool call, but it must not be consulted.
            return (
              status: 200,
              body:
                  '{"choices":[{"message":{"tool_calls":[{"id":"c1",'
                  '"function":{"name":"get_time","arguments":"{}"}}]}}]}',
            );
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      final capabilities = await provider.probe({
        'base_url': server.base.toString(),
        'capabilities': {'native_tools': 'false'},
      });
      expect(capabilities.nativeTools, isFalse);
    });

    test('falls back to meta.n_ctx_train from /v1/models', () async {
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (status: 200, body: '{}');
          case '/v1/models':
            return (
              status: 200,
              body: '{"data":[{"id":"local","meta":{"n_ctx_train":16384}}]}',
            );
          case '/v1/chat/completions':
            return (status: 200, body: '{"choices":[]}');
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      final capabilities = await provider.probe({
        'base_url': server.base.toString(),
      });
      expect(capabilities.contextTokens, 16384);
    });

    test('the probe POSTs to /v1/chat/completions', () async {
      String? chatPath;
      final server = _FakeServer((path) async {
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (status: 200, body: '{}');
          case '/v1/chat/completions':
            chatPath = path;
            return (
              status: 200,
              body: '{"choices":[{"message":{"content":"hi"}}]}',
            );
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      await provider.probe({'base_url': server.base.toString()});
      expect(chatPath, '/v1/chat/completions');
    });

    test('the probe requests /health and /props at the server root', () async {
      final paths = <String>[];
      final server = _FakeServer((path) async {
        paths.add(path);
        switch (path) {
          case '/health':
            return (status: 200, body: '{"status":"ok"}');
          case '/props':
            return (
              status: 200,
              body: '{"default_generation_settings":{"n_ctx":4096}}',
            );
          case '/v1/chat/completions':
            return (status: 200, body: '{"choices":[]}');
          default:
            return (status: 404, body: '{}');
        }
      });
      await server.start();
      addTearDown(server.close);

      const provider = LlamaCppProvider();
      await provider.probe({'base_url': server.base.toString()});

      // `../health` and `../props` resolve against `/v1/` to the root; the
      // model surface stays under `/v1`.
      expect(paths, contains('/health'));
      expect(paths, contains('/props'));
      expect(paths, isNot(contains('/v1/health')));
      expect(paths, isNot(contains('/v1/props')));
    });

    test('create() returns a LlamaCppLlm', () {
      const provider = LlamaCppProvider();
      final port = provider.create(const {
        'base_url': 'http://127.0.0.1:8080/v1',
      }, LlmCapabilities(false, false, true, null));
      expect(port, isA<LlamaCppLlm>());
    });
  });
}

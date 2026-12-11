// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_app/data/chat_repository.dart';
import 'package:alteri_one_app/domain/chat_error.dart';
import 'package:alteri_one_app/domain/chat_message.dart';
import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final Uri _baseUrl = Uri.parse('http://127.0.0.1:4242');

ApiChatRepository _repository(MockClient httpClient) => ApiChatRepository(
  AlteriOneClient(baseUrl: _baseUrl, httpClient: httpClient),
);

http.Response _json(Object? body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

void main() {
  group('createRun', () {
    test('starts a chat run and returns the run id', () async {
      late Map<String, Object?> body;
      final ApiChatRepository repository = _repository(
        MockClient((http.Request request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/runs');
          body = jsonDecode(request.body) as Map<String, Object?>;
          return _json({'run_id': 'run-7'});
        }),
      );

      expect(
        await repository.createRun(profile: 'assistant', input: 'hello'),
        'run-7',
      );
      expect(body['profile'], 'assistant');
      expect(body['input'], 'hello');
      expect(body['mode'], 'chat');
    });

    test('401 and 403 become ChatUnauthorizedError', () async {
      for (final int status in <int>[401, 403]) {
        final ApiChatRepository repository = _repository(
          MockClient((_) async => http.Response('unauthorized', status)),
        );

        await expectLater(
          repository.createRun(profile: 'assistant', input: 'hello'),
          throwsA(isA<ChatUnauthorizedError>()),
          reason: 'status $status',
        );
      }
    });

    test('a 5xx becomes the fixed message, never the response body', () async {
      final ApiChatRepository repository = _repository(
        MockClient(
          (_) async => http.Response('owner token and stack trace', 500),
        ),
      );

      await expectLater(
        repository.createRun(profile: 'assistant', input: 'hello'),
        throwsA(
          isA<ChatFailure>()
              .having(
                (ChatFailure e) => e.message,
                'message',
                'the daemon could not complete the request',
              )
              .having(
                (ChatFailure e) => e.message,
                'message',
                isNot(contains('stack trace')),
              ),
        ),
      );
    });

    test('a 4xx keeps the daemon message', () async {
      final ApiChatRepository repository = _repository(
        MockClient(
          (_) async =>
              http.Response('invalid_request: the profile is unknown', 400),
        ),
      );

      await expectLater(
        repository.createRun(profile: 'assistant', input: 'hello'),
        throwsA(
          isA<ChatFailure>().having(
            (ChatFailure e) => e.message,
            'message',
            contains('the profile is unknown'),
          ),
        ),
      );
    });

    test('a transport error becomes the unreachable failure', () async {
      final ApiChatRepository repository = _repository(
        MockClient(
          (_) async => throw http.ClientException('connection refused'),
        ),
      );

      await expectLater(
        repository.createRun(profile: 'assistant', input: 'hello'),
        throwsA(
          isA<ChatFailure>().having(
            (ChatFailure e) => e.message,
            'message',
            'the daemon is unreachable',
          ),
        ),
      );
    });
  });

  group('getTranscript', () {
    test('decodes entries, tool calls, results, seq, and taints', () async {
      final ApiChatRepository repository = _repository(
        MockClient((http.Request request) async {
          expect(request.method, 'GET');
          expect(request.url.path, '/v1/runs/run-1/transcript');
          return _json({
            'run_id': 'run-1',
            'entries': [
              {
                'seq': 1,
                'role': 'user',
                'text': 'read the file',
                'tool_calls': <Object?>[],
                'tool_results': <Object?>[],
                'taints': <String>[],
                'at': '2026-12-07T10:00:00.000Z',
              },
              {
                'seq': 2,
                'role': 'assistant',
                'text': 'on it',
                'tool_calls': [
                  {
                    'id': 'call-1',
                    'name': 'read_file',
                    'input': {'path': 'lib/a.dart'},
                    'malformed': false,
                    'reason': null,
                  },
                ],
                'tool_results': <Object?>[],
                'taints': <String>['untrusted.web'],
                'at': '2026-12-07T10:00:01.000Z',
              },
              {
                'seq': 3,
                'role': 'tool',
                'text': '',
                'tool_calls': <Object?>[],
                'tool_results': [
                  {
                    'call_id': 'call-1',
                    'value': {'content': 'void main() {}'},
                    'error': null,
                  },
                ],
                'taints': <String>['untrusted.web'],
                'at': '2026-12-07T10:00:02.000Z',
              },
            ],
          });
        }),
      );

      final List<ChatMessage> messages = await repository.getTranscript(
        'run-1',
      );

      expect(messages, hasLength(3));
      expect(messages.first.role, ChatRole.user);
      expect(messages.first.seq, 1);
      expect(messages.first.taints, isEmpty);
      expect(messages[1].role, ChatRole.assistant);
      expect(messages[1].seq, 2);
      expect(messages[1].taints, <String>['untrusted.web']);
      expect(messages[1].at, DateTime.utc(2026, 12, 7, 10, 0, 1));

      final ChatToolCall call = messages[1].toolCalls.single;
      expect(call.id, 'call-1');
      expect(call.name, 'read_file');
      expect(call.input, {'path': 'lib/a.dart'});
      expect(call.malformed, isFalse);

      final ChatToolResult result = messages[2].toolResults.single;
      expect(messages[2].role, ChatRole.tool);
      expect(result.callId, 'call-1');
      expect(result.value, {'content': 'void main() {}'});
      expect(result.error, isNull);
    });

    test('an unknown role maps to system', () async {
      final ApiChatRepository repository = _repository(
        MockClient(
          (_) async => _json({
            'run_id': 'run-1',
            'entries': [
              {
                'seq': 0,
                'role': 'narrator',
                'text': 'aside',
                'tool_calls': <Object?>[],
                'tool_results': <Object?>[],
                'taints': <String>[],
                'at': '2026-12-07T10:00:00.000Z',
              },
            ],
          }),
        ),
      );

      final List<ChatMessage> messages = await repository.getTranscript(
        'run-1',
      );

      expect(messages.single.role, ChatRole.system);
    });

    test('a 403 missing read.io becomes ChatUnauthorizedError', () async {
      final ApiChatRepository repository = _repository(
        MockClient((_) async => http.Response('forbidden', 403)),
      );

      await expectLater(
        repository.getTranscript('run-1'),
        throwsA(isA<ChatUnauthorizedError>()),
      );
    });
  });
}

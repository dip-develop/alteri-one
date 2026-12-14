// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_app/data/triggers_repository.dart';
import 'package:alteri_one_app/domain/read_only_notice.dart';
import 'package:alteri_one_app/domain/trigger_error.dart';
import 'package:alteri_one_app/domain/trigger_info.dart';
import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final Uri _baseUrl = Uri.parse('http://127.0.0.1:4242');

ApiTriggersRepository _repository(MockClient httpClient) =>
    ApiTriggersRepository(
      AlteriOneClient(baseUrl: _baseUrl, httpClient: httpClient),
    );

http.Response _json(Object? body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

void main() {
  test('lists the triggers and decodes the optional timestamps', () async {
    final ApiTriggersRepository repository = _repository(
      MockClient((http.Request request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/v1/triggers');
        return _json({
          'triggers': [
            {
              'id': 'nightly',
              'profile': 'assistant',
              'enabled': true,
              'last_fired': '2026-12-10T23:00:00.000Z',
              'next_fire': '2026-12-11T23:00:00.000Z',
            },
            {'id': 'webhook', 'profile': 'task', 'enabled': false},
          ],
        });
      }),
    );

    final List<TriggerInfo> triggers = await repository.listTriggers();

    expect(triggers, hasLength(2));
    expect(triggers.first.id, 'nightly');
    expect(triggers.first.profile, 'assistant');
    expect(triggers.first.enabled, isTrue);
    expect(triggers.first.lastFired, DateTime.utc(2026, 12, 10, 23));
    expect(triggers.first.nextFire, DateTime.utc(2026, 12, 11, 23));
    expect(triggers.last.id, 'webhook');
    expect(triggers.last.enabled, isFalse);
    expect(triggers.last.lastFired, isNull);
    expect(triggers.last.nextFire, isNull);
  });

  test('setEnabled sends the PATCH and decodes the new state', () async {
    final ApiTriggersRepository repository = _repository(
      MockClient((http.Request request) async {
        expect(request.method, 'PATCH');
        expect(request.url.path, '/v1/triggers/nightly');
        expect(jsonDecode(request.body), {'enabled': false});
        return _json({
          'id': 'nightly',
          'profile': 'assistant',
          'enabled': false,
        });
      }),
    );

    final TriggerInfo trigger = await repository.setEnabled('nightly', false);

    expect(trigger.id, 'nightly');
    expect(trigger.enabled, isFalse);
  });

  test('a 403 on the PATCH becomes TriggerReadOnlyError', () async {
    final ApiTriggersRepository repository = _repository(
      MockClient((_) async => http.Response('forbidden', 403)),
    );

    await expectLater(
      repository.setEnabled('nightly', true),
      throwsA(
        isA<TriggerReadOnlyError>().having(
          (TriggerError error) => error.message,
          'message',
          allOf(contains('read-only'), contains('admin')),
        ),
      ),
    );
  });

  test(
    'a 401 or 403 on the list becomes the generic read-only error',
    () async {
      for (final int status in <int>[401, 403]) {
        final ApiTriggersRepository repository = _repository(
          MockClient((_) async => http.Response('forbidden', status)),
        );

        await expectLater(
          repository.listTriggers(),
          throwsA(
            isA<TriggerReadOnlyError>().having(
              (TriggerError error) => error.message,
              'message',
              allOf(readOnlyNotice, isNot(contains('admin'))),
            ),
          ),
        );
      }
    },
  );

  test('a 5xx becomes the fixed message, never the response body', () async {
    final ApiTriggersRepository repository = _repository(
      MockClient(
        (_) async => http.Response('owner token and stack trace', 500),
      ),
    );

    await expectLater(
      repository.listTriggers(),
      throwsA(
        isA<TriggerFailure>().having(
          (TriggerFailure error) => error.message,
          'message',
          'the daemon could not complete the request',
        ),
      ),
    );
  });

  test('a transport error becomes the unreachable failure', () async {
    final ApiTriggersRepository repository = _repository(
      MockClient((_) async => throw http.ClientException('connection refused')),
    );

    await expectLater(
      repository.setEnabled('nightly', true),
      throwsA(
        isA<TriggerFailure>().having(
          (TriggerFailure error) => error.message,
          'message',
          'the daemon is unreachable',
        ),
      ),
    );
  });
}

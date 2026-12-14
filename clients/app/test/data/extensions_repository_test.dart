// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_app/data/extensions_repository.dart';
import 'package:alteri_one_app/domain/extension_info.dart';
import 'package:alteri_one_app/domain/extensions_error.dart';
import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final Uri _baseUrl = Uri.parse('http://127.0.0.1:4242');

ApiExtensionsRepository _repository(MockClient httpClient) =>
    ApiExtensionsRepository(
      AlteriOneClient(baseUrl: _baseUrl, httpClient: httpClient),
    );

http.Response _json(Object? body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

void main() {
  test('lists the extensions and decodes every lifecycle state', () async {
    final ApiExtensionsRepository repository = _repository(
      MockClient((http.Request request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/v1/extensions');
        return _json({
          'extensions': [
            {'id': 'weather', 'state': 'loaded'},
            {'id': 'greeter', 'state': 'draining'},
            {'id': 'broken', 'state': 'crashed'},
            {'id': 'idle', 'state': 'stopped'},
            {'id': 'future', 'state': 'hibernating'},
          ],
        });
      }),
    );

    final List<ExtensionInfo> extensions = await repository.listExtensions();

    expect(
      extensions.map((ExtensionInfo extension) => extension.state),
      <ExtensionState>[
        ExtensionState.loaded,
        ExtensionState.draining,
        ExtensionState.crashed,
        ExtensionState.stopped,
        ExtensionState.unknown,
      ],
    );
    expect(extensions.last.id, 'future');
    expect(extensions.last.stateName, 'hibernating');
  });

  test('a 403 becomes ExtensionsReadOnlyError', () async {
    final ApiExtensionsRepository repository = _repository(
      MockClient((_) async => http.Response('forbidden', 403)),
    );

    await expectLater(
      repository.listExtensions(),
      throwsA(
        isA<ExtensionsReadOnlyError>().having(
          (ExtensionsError error) => error.message,
          'message',
          contains('read-only'),
        ),
      ),
    );
  });

  test('a 5xx becomes the fixed message, never the response body', () async {
    final ApiExtensionsRepository repository = _repository(
      MockClient(
        (_) async => http.Response('owner token and stack trace', 500),
      ),
    );

    await expectLater(
      repository.listExtensions(),
      throwsA(
        isA<ExtensionsFailure>()
            .having(
              (ExtensionsFailure error) => error.message,
              'message',
              'the daemon could not complete the request',
            )
            .having(
              (ExtensionsFailure error) => error.message,
              'message',
              isNot(contains('stack trace')),
            ),
      ),
    );
  });

  test('a transport error becomes the unreachable failure', () async {
    final ApiExtensionsRepository repository = _repository(
      MockClient((_) async => throw http.ClientException('connection refused')),
    );

    await expectLater(
      repository.listExtensions(),
      throwsA(
        isA<ExtensionsFailure>().having(
          (ExtensionsFailure error) => error.message,
          'message',
          'the daemon is unreachable',
        ),
      ),
    );
  });
}

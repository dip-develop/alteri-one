// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_app/data/doctor_repository.dart';
import 'package:alteri_one_app/domain/diagnostics_error.dart';
import 'package:alteri_one_app/domain/doctor_report.dart';
import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final Uri _baseUrl = Uri.parse('http://127.0.0.1:4242');

ApiDoctorRepository _repository(MockClient httpClient) => ApiDoctorRepository(
  AlteriOneClient(baseUrl: _baseUrl, httpClient: httpClient),
);

http.Response _json(Object? body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

void main() {
  test('decodes the checks, their statuses, and the scopes', () async {
    final ApiDoctorRepository repository = _repository(
      MockClient((http.Request request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/v1/doctor');
        return _json({
          'checks': [
            {'name': 'daemon', 'status': 'ok', 'detail': 'reachable'},
            {'name': 'providers', 'status': 'warn', 'detail': 'no model'},
            {
              'name': 'llama_tools',
              'status': 'fail',
              'detail': 'tools exposed',
            },
            {'name': 'distribution', 'status': 'skipped', 'detail': 'no file'},
            {'name': 'future', 'status': 'unknown-status', 'detail': 'new'},
          ],
          'scopes': <String>['read', 'run'],
        });
      }),
    );

    final DoctorReport report = await repository.getDoctorReport();

    expect(
      report.checks.map((DoctorCheck check) => check.status),
      <DoctorCheckStatus>[
        DoctorCheckStatus.ok,
        DoctorCheckStatus.warn,
        DoctorCheckStatus.fail,
        DoctorCheckStatus.skipped,
        DoctorCheckStatus.unknown,
      ],
    );
    expect(report.checks[2].failed, isTrue);
    expect(report.checks[2].detail, 'tools exposed');
    expect(report.checks[4].statusName, 'unknown-status');
    expect(report.scopes, <String>['read', 'run']);
  });

  test('a 403 becomes DiagnosticsReadOnlyError', () async {
    final ApiDoctorRepository repository = _repository(
      MockClient((_) async => http.Response('forbidden', 403)),
    );

    await expectLater(
      repository.getDoctorReport(),
      throwsA(
        isA<DiagnosticsReadOnlyError>().having(
          (DiagnosticsError error) => error.message,
          'message',
          contains('read-only'),
        ),
      ),
    );
  });

  test('a 5xx becomes the fixed message, never the response body', () async {
    final ApiDoctorRepository repository = _repository(
      MockClient(
        (_) async => http.Response('owner token and stack trace', 500),
      ),
    );

    await expectLater(
      repository.getDoctorReport(),
      throwsA(
        isA<DiagnosticsFailure>()
            .having(
              (DiagnosticsFailure error) => error.message,
              'message',
              'the daemon could not complete the request',
            )
            .having(
              (DiagnosticsFailure error) => error.message,
              'message',
              isNot(contains('stack trace')),
            ),
      ),
    );
  });

  test('a transport error becomes the unreachable failure', () async {
    final ApiDoctorRepository repository = _repository(
      MockClient((_) async => throw http.ClientException('connection refused')),
    );

    await expectLater(
      repository.getDoctorReport(),
      throwsA(
        isA<DiagnosticsFailure>().having(
          (DiagnosticsFailure error) => error.message,
          'message',
          'the daemon is unreachable',
        ),
      ),
    );
  });
}

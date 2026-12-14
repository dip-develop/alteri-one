// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_app/data/approvals_repository.dart';
import 'package:alteri_one_app/domain/approval_error.dart';
import 'package:alteri_one_app/domain/approval_info.dart';
import 'package:alteri_one_app/domain/read_only_notice.dart';
import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final Uri _baseUrl = Uri.parse('http://127.0.0.1:4242');

ApiApprovalsRepository _repository(MockClient httpClient) =>
    ApiApprovalsRepository(
      AlteriOneClient(baseUrl: _baseUrl, httpClient: httpClient),
    );

http.Response _json(Object? body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

void main() {
  test(
    'listApprovals maps the pending approvals, nested input, and deadline',
    () async {
      final ApiApprovalsRepository repository = _repository(
        MockClient((http.Request request) async {
          expect(request.method, 'GET');
          expect(request.url.path, '/v1/approvals');
          expect(request.url.queryParameters['pending'], 'true');
          return _json({
            'approvals': [
              {
                'id': 'a1',
                'run_id': 'run-1',
                'tool': 'shell',
                'input': {
                  'command': 'ls -la',
                  'nested': {'recursive': true},
                },
                'deadline': '2026-12-14T10:05:00.000Z',
              },
              {
                'id': 'a2',
                'run_id': 'run-1',
                'tool': 'read_file',
                'input': null,
                'deadline': '2026-12-14T10:05:00.000Z',
              },
            ],
          });
        }),
      );

      final List<ApprovalInfo> approvals = await repository.listApprovals();

      expect(approvals, hasLength(2));
      expect(approvals.first.id, 'a1');
      expect(approvals.first.runId, 'run-1');
      expect(approvals.first.tool, 'shell');
      expect(approvals.first.input, {
        'command': 'ls -la',
        'nested': {'recursive': true},
      });
      expect(approvals.first.deadline, DateTime.utc(2026, 12, 14, 10, 5));
      expect(approvals.last.id, 'a2');
      expect(approvals.last.input, isNull);
      expect(approvals.last.deadline, DateTime.utc(2026, 12, 14, 10, 5));
    },
  );

  test('decideApproval sends the approval id and the decision', () async {
    final List<String> paths = <String>[];
    final List<Object?> bodies = <Object?>[];
    final ApiApprovalsRepository repository = _repository(
      MockClient((http.Request request) async {
        expect(request.method, 'POST');
        paths.add(request.url.path);
        bodies.add(jsonDecode(request.body));
        return _json({'id': 'a1', 'approved': true});
      }),
    );

    await repository.decideApproval('a1', true);
    await repository.decideApproval('a2', false);

    expect(paths, <String>['/v1/approvals/a1', '/v1/approvals/a2']);
    expect(bodies, <Object?>[
      {'approved': true},
      {'approved': false},
    ]);
  });

  test(
    'a 401 or 403 on the list becomes the generic read-only error',
    () async {
      for (final int status in <int>[401, 403]) {
        final ApiApprovalsRepository repository = _repository(
          MockClient((_) async => http.Response('forbidden', status)),
        );

        await expectLater(
          repository.listApprovals(),
          throwsA(
            isA<ApprovalReadOnlyError>().having(
              (ApprovalError error) => error.message,
              'message',
              allOf(
                readOnlyNotice,
                isNot(contains('admin')),
                isNot(contains('approve')),
              ),
            ),
          ),
          reason: 'status $status',
        );
      }
    },
  );

  test('a 403 on a decision becomes the approve read-only error', () async {
    final ApiApprovalsRepository repository = _repository(
      MockClient((_) async => http.Response('forbidden', 403)),
    );

    await expectLater(
      repository.decideApproval('a1', true),
      throwsA(
        isA<ApprovalReadOnlyError>().having(
          (ApprovalError error) => error.message,
          'message',
          approvalApproveReadOnlyNotice,
        ),
      ),
    );
  });

  test('a 404 becomes the not-found error', () async {
    final ApiApprovalsRepository decideRepository = _repository(
      MockClient((_) async => http.Response('not found', 404)),
    );

    await expectLater(
      decideRepository.decideApproval('missing', true),
      throwsA(
        isA<ApprovalNotFoundError>().having(
          (ApprovalError error) => error.message,
          'message',
          'the approval was not found',
        ),
      ),
    );

    final ApiApprovalsRepository listRepository = _repository(
      MockClient((_) async => http.Response('not found', 404)),
    );

    await expectLater(
      listRepository.listApprovals(),
      throwsA(isA<ApprovalNotFoundError>()),
    );
  });

  test('a 409 becomes the already-decided error', () async {
    final ApiApprovalsRepository repository = _repository(
      MockClient((_) async => http.Response('conflict', 409)),
    );

    await expectLater(
      repository.decideApproval('a1', true),
      throwsA(
        isA<ApprovalAlreadyDecidedError>().having(
          (ApprovalError error) => error.message,
          'message',
          'the approval was already decided',
        ),
      ),
    );
  });

  test('a 5xx becomes the fixed message, never the response body', () async {
    final ApiApprovalsRepository repository = _repository(
      MockClient(
        (_) async => http.Response('owner token and stack trace', 500),
      ),
    );

    await expectLater(
      repository.listApprovals(),
      throwsA(
        isA<ApprovalFailure>().having(
          (ApprovalFailure error) => error.message,
          'message',
          allOf(
            'the daemon could not complete the request',
            isNot(contains('owner token')),
            isNot(contains('stack trace')),
          ),
        ),
      ),
    );
  });

  test('a transport error becomes the unreachable failure', () async {
    final ApiApprovalsRepository repository = _repository(
      MockClient((_) async => throw http.ClientException('connection refused')),
    );

    await expectLater(
      repository.decideApproval('a1', true),
      throwsA(
        isA<ApprovalFailure>().having(
          (ApprovalFailure error) => error.message,
          'message',
          'the daemon is unreachable',
        ),
      ),
    );
  });
}

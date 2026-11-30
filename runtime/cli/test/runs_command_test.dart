// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// `alterione runs` (docs/spec/clients-cli.md, section 19; docs/plan/M6.md
/// Step 14): each subcommand, the `--json` shapes, the exit codes, and the
/// stopped-daemon message. A fake `package:http` client stands in for the
/// daemon so no real server is needed.
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final Uri _base = Uri.parse('http://127.0.0.1:4242');

http.Response _json(Object? body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

ClientBuilder _builder(http.Client client) =>
    (Uri baseUrl, {String? token}) =>
        AlteriOneClient(baseUrl: baseUrl, token: token, httpClient: client);

AlteriOneCli _cli(http.Client client, {StringBuffer? out, StringBuffer? err}) =>
    AlteriOneCli(
      baseUrl: _base,
      out: out ?? StringBuffer(),
      err: err ?? StringBuffer(),
      clientBuilder: _builder(client),
    );

Map<String, Object?> _run(String id, String state) => <String, Object?>{
  'id': id,
  'profile': 'task',
  'state': state,
  'session_id': null,
  'result': null,
  'created_at': '2026-11-25T10:00:00.000Z',
  'steps': 3,
  'changed_files': <String>['lib/main.dart'],
};

void main() {
  group('runs ls', () {
    test('lists runs with id, state, and profile', () async {
      final StringBuffer out = StringBuffer();
      final MockClient client = MockClient((http.Request request) async {
        if (request.url.path == '/v1/runs') {
          return _json(<String, Object?>{
            'runs': <Object?>[
              _run('run-1', 'running'),
              _run('run-2', 'completed'),
            ],
          });
        }
        return http.Response('not found', 404);
      });

      final int code = await _cli(client, out: out).run(<String>['runs', 'ls']);

      expect(code, ExitCode.success);
      expect(out.toString(), contains('run-1'));
      expect(out.toString(), contains('running'));
      expect(out.toString(), contains('run-2'));
    });

    test('--state and --limit reach the query', () async {
      final StringBuffer out = StringBuffer();
      late Uri seen;
      final MockClient client = MockClient((http.Request request) async {
        seen = request.url;
        return _json(<String, Object?>{'runs': <Object?>[]});
      });

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'ls', '--state', 'running', '--limit', '5']);

      expect(code, ExitCode.success);
      expect(seen.queryParameters['state'], 'running');
      expect(seen.queryParameters['limit'], '5');
    });

    test('--json emits a runs array', () async {
      final StringBuffer out = StringBuffer();
      final MockClient client = MockClient(
        (http.Request request) async => _json(<String, Object?>{
          'runs': <Object?>[_run('run-1', 'running')],
        }),
      );

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'ls', '--json']);

      expect(code, ExitCode.success);
      final Object? decoded = jsonDecode(out.toString());
      final List<Object?> runs =
          (decoded! as Map<String, Object?>)['runs']! as List<Object?>;
      expect(runs, hasLength(1));
      expect((runs.single! as Map<String, Object?>)['id'], 'run-1');
    });

    test('a non-integer --limit is a usage error (exit 2)', () async {
      final MockClient client = MockClient(
        (http.Request request) async =>
            throw StateError('must not call daemon'),
      );

      final int code = await _cli(client)
          .run(<String>['runs', 'ls', '--limit', 'many']);

      expect(code, ExitCode.usage);
    });
  });

  group('runs show', () {
    test('prints the run state and changed files', () async {
      final StringBuffer out = StringBuffer();
      final MockClient client = MockClient(
        (http.Request request) async => _json(_run('run-1', 'completed')),
      );

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'show', 'run-1']);

      expect(code, ExitCode.success);
      expect(out.toString(), contains('run-1'));
      expect(out.toString(), contains('completed'));
      expect(out.toString(), contains('lib/main.dart'));
    });

    test('--json emits the run object', () async {
      final StringBuffer out = StringBuffer();
      final MockClient client = MockClient(
        (http.Request request) async => _json(_run('run-1', 'completed')),
      );

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'show', 'run-1', '--json']);

      expect(code, ExitCode.success);
      final Object? decoded = jsonDecode(out.toString());
      expect((decoded! as Map<String, Object?>)['id'], 'run-1');
    });

    test('a missing id is a usage error (exit 2)', () async {
      final MockClient client = MockClient(
        (http.Request request) async =>
            throw StateError('must not call daemon'),
      );

      final int code = await _cli(client).run(<String>['runs', 'show']);

      expect(code, ExitCode.usage);
    });
  });

  group('runs lifecycle', () {
    test('cancel posts :cancel and reports the new state', () async {
      final StringBuffer out = StringBuffer();
      late String seenPath;
      final MockClient client = MockClient((http.Request request) async {
        seenPath = request.url.path;
        return _json(_run('run-1', 'cancelled'));
      });

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'cancel', 'run-1']);

      expect(code, ExitCode.success);
      expect(seenPath, '/v1/runs/run-1:cancel');
      expect(out.toString(), contains('cancelled'));
    });

    test('pause posts :pause', () async {
      final StringBuffer out = StringBuffer();
      late String seenPath;
      final MockClient client = MockClient((http.Request request) async {
        seenPath = request.url.path;
        return _json(_run('run-1', 'paused'));
      });

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'pause', 'run-1']);

      expect(code, ExitCode.success);
      expect(seenPath, '/v1/runs/run-1:pause');
      expect(out.toString(), contains('paused'));
    });

    test('resume posts :resume', () async {
      final StringBuffer out = StringBuffer();
      late String seenPath;
      final MockClient client = MockClient((http.Request request) async {
        seenPath = request.url.path;
        return _json(_run('run-1', 'running'));
      });

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'resume', 'run-1']);

      expect(code, ExitCode.success);
      expect(seenPath, '/v1/runs/run-1:resume');
      expect(out.toString(), contains('resumed'));
    });
  });

  group('runs checkpoints', () {
    test('lists checkpoints and marks non-restorable files', () async {
      final StringBuffer out = StringBuffer();
      final MockClient client = MockClient((http.Request request) async {
        if (request.url.path == '/v1/runs/run-1/checkpoints') {
          return _json(<String, Object?>{
            'checkpoints': <Object?>[
              <String, Object?>{
                'cp_id': 'cp-1',
                'files': <Object?>[
                  <String, Object?>{
                    'path': 'lib/main.dart',
                    'sha256': 'abc',
                    'restorable': true,
                  },
                  <String, Object?>{
                    'path': 'big.bin',
                    'sha256': 'def',
                    'restorable': false,
                    'marker': 'not restorable',
                  },
                ],
                'transcript_seq': 7,
                'at': '2026-11-25T10:01:00.000Z',
              },
            ],
          });
        }
        return http.Response('not found', 404);
      });

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'checkpoints', 'run-1']);

      expect(code, ExitCode.success);
      expect(out.toString(), contains('cp-1'));
      expect(out.toString(), contains('lib/main.dart'));
      expect(out.toString(), contains('not restorable'));
    });

    test('--json emits the checkpoints array', () async {
      final StringBuffer out = StringBuffer();
      final MockClient client = MockClient(
        (http.Request request) async => _json(<String, Object?>{
          'checkpoints': <Object?>[
            <String, Object?>{
              'cp_id': 'cp-1',
              'files': <Object?>[],
              'transcript_seq': 7,
              'at': '2026-11-25T10:01:00.000Z',
            },
          ],
        }),
      );

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'checkpoints', 'run-1', '--json']);

      expect(code, ExitCode.success);
      final Object? decoded = jsonDecode(out.toString());
      final List<Object?> checkpoints =
          (decoded! as Map<String, Object?>)['checkpoints']! as List<Object?>;
      expect(checkpoints, hasLength(1));
      expect((checkpoints.single! as Map<String, Object?>)['cp_id'], 'cp-1');
    });
  });

  group('runs restore', () {
    test('posts :restore with confirm and reports the run', () async {
      final StringBuffer out = StringBuffer();
      late http.Request seen;
      final MockClient client = MockClient((http.Request request) async {
        seen = request;
        return _json(_run('run-1', 'running'));
      });

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'restore', 'run-1', 'cp-1']);

      expect(code, ExitCode.success);
      expect(seen.method, 'POST');
      expect(seen.url.path, '/v1/runs/run-1/checkpoints/cp-1:restore');
      expect(jsonDecode(seen.body), <String, Object?>{'confirm': true});
      expect(out.toString(), contains('cp-1'));
    });

    test('--json emits the run object', () async {
      final StringBuffer out = StringBuffer();
      final MockClient client = MockClient(
        (http.Request request) async => _json(_run('run-1', 'running')),
      );

      final int code = await _cli(
        client,
        out: out,
      ).run(<String>['runs', 'restore', 'run-1', 'cp-1', '--json']);

      expect(code, ExitCode.success);
      final Object? decoded = jsonDecode(out.toString());
      expect((decoded! as Map<String, Object?>)['id'], 'run-1');
    });

    test('a missing checkpoint is a usage error (exit 2)', () async {
      final MockClient client = MockClient(
        (http.Request request) async =>
            throw StateError('must not call daemon'),
      );

      final int code = await _cli(client)
          .run(<String>['runs', 'restore', 'run-1']);

      expect(code, ExitCode.usage);
    });
  });

  group('runs errors', () {
    test('an unknown subcommand is a usage error (exit 2)', () async {
      final MockClient client = MockClient(
        (http.Request request) async =>
            throw StateError('must not call daemon'),
      );

      final int code = await _cli(client).run(<String>['runs', 'bogus']);

      expect(code, ExitCode.usage);
    });

    test('a stopped daemon exits 3 and suggests serve', () async {
      final StringBuffer err = StringBuffer();
      final MockClient client = MockClient(
        (http.Request request) async =>
            throw const SocketException('connection refused'),
      );

      final int code = await _cli(client, err: err).run(<String>['runs', 'ls']);

      expect(code, ExitCode.daemonUnavailable);
      expect(err.toString(), contains('alterione serve'));
    });

    test('a rejected token exits 4', () async {
      final MockClient client = MockClient(
        (http.Request request) async => http.Response('unauthorized', 401),
      );

      final int code = await _cli(client).run(<String>['runs', 'ls']);

      expect(code, ExitCode.authentication);
    });

    test('a 404 on show exits 1 (generic failure)', () async {
      final MockClient client = MockClient(
        (http.Request request) async => http.Response('run not found', 404),
      );

      final int code = await _cli(client).run(<String>['runs', 'show', 'nope']);

      expect(code, ExitCode.failure);
    });
  });
}

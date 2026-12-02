// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:isolate';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:alteri_one_sdk/src/runtime.dart';
import 'package:test/test.dart';

ToolSpec _spec(String name) => ToolSpec.defaults(
  name: name,
  llmName: 'ext__$name',
  description: 'test tool $name',
  risk: Risk.read,
);

void main() {
  group('ExtensionRuntime registration', () {
    test('builds the handler map from register', () {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('forecast'), (input) async => input);
        ctx.tool(_spec('alerts'), (input) async => input);
      });
      expect(runtime.toolNames, ['forecast', 'alerts']);
    });

    test('records an observer per topic', () {
      final runtime = ExtensionRuntime((ctx) {
        ctx.observe(StateTopic.runs, (event) async {});
        ctx.observe(StateTopic.approvals, (event) async {});
      });
      expect(runtime.observedTopics, [StateTopic.runs, StateTopic.approvals]);
    });

    test('records a memory backend handle', () {
      final backend = Object();
      final runtime = ExtensionRuntime(
        (ctx) => ctx.provideMemoryBackend(backend),
      );
      expect(runtime.memoryBackend, same(backend));
    });
  });

  group('ExtensionRuntime dispatch', () {
    test('a call frame returns call.result with the handler output', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('echo'), (input) async => input['value']);
      });
      final replies = <Map<String, Object?>>[];
      await runtime.handle({
        'kind': 'call',
        'id': '1',
        'tool': 'echo',
        'input': {'value': 42},
      }, replies.add);

      expect(replies, [
        {'kind': 'call.result', 'id': '1', 'output': 42},
      ]);
    });

    test('an unknown tool returns call.error tool_unavailable', () async {
      final runtime = ExtensionRuntime((ctx) {});
      final replies = <Map<String, Object?>>[];
      await runtime.handle({
        'kind': 'call',
        'id': '2',
        'tool': 'missing',
      }, replies.add);

      expect(replies.single['kind'], 'call.error');
      expect(replies.single['code'], 'tool_unavailable');
      expect(replies.single['id'], '2');
    });

    test('a throwing handler returns call.error failed', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('boom'), (input) async => throw StateError('kaboom'));
      });
      final replies = <Map<String, Object?>>[];
      await runtime.handle({
        'kind': 'call',
        'id': '3',
        'tool': 'boom',
      }, replies.add);

      expect(replies.single['kind'], 'call.error');
      expect(replies.single['code'], 'failed');
      expect(replies.single['message'], contains('kaboom'));
    });

    test(
      'a cancel frame cancels the in-flight call and drops its result',
      () async {
        final runtime = ExtensionRuntime((ctx) {
          ctx.tool(_spec('slow'), (input) async => input);
        });
        final replies = <Map<String, Object?>>[];
        final call = runtime.handle({
          'kind': 'call',
          'id': '4',
          'tool': 'slow',
        }, replies.add);
        await runtime.handle({'kind': 'cancel', 'id': '4'}, replies.add);
        await call;

        expect(replies, isEmpty);
      },
    );

    test('an unknown frame kind is ignored', () async {
      final runtime = ExtensionRuntime((ctx) {});
      final replies = <Map<String, Object?>>[];
      await runtime.handle({'kind': 'resync_required', 'id': '9'}, replies.add);
      expect(replies, isEmpty);
    });
  });

  group('ExtensionRuntime host client', () {
    test('a host read emits host.request and awaits host.result', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('reader'), (input) => ctx.host.read('/data/a.txt'));
      });
      final replies = <Map<String, Object?>>[];
      final call = runtime.handle({
        'kind': 'call',
        'id': 'c1',
        'tool': 'reader',
      }, replies.add);

      final request = replies.firstWhere(
        (m) => m['kind'] == hostRequestFrameKind,
      );
      expect(request['op'], 'read');
      expect(request['args'], {'path': '/data/a.txt'});

      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': request['id'],
        'result': 'hello',
      }, replies.add);
      await call;

      expect(replies.firstWhere((m) => m['kind'] == callResultFrameKind), {
        'kind': 'call.result',
        'id': 'c1',
        'output': 'hello',
      });
    });

    test('host.error becomes a HostCallException', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('reader'), (input) async {
          try {
            return await ctx.host.read('/secret');
          } on HostCallException catch (e) {
            return 'err:${e.code}';
          }
        });
      });
      final replies = <Map<String, Object?>>[];
      final call = runtime.handle({
        'kind': 'call',
        'id': 'c2',
        'tool': 'reader',
      }, replies.add);

      final request = replies.firstWhere(
        (m) => m['kind'] == hostRequestFrameKind,
      );
      await runtime.handle({
        'kind': hostErrorFrameKind,
        'id': request['id'],
        'code': 'forbidden',
        'message': 'no permission',
      }, replies.add);
      await call;

      expect(replies.firstWhere((m) => m['kind'] == callResultFrameKind), {
        'kind': 'call.result',
        'id': 'c2',
        'output': 'err:forbidden',
      });
    });

    test('two concurrent host calls keep their own correlation ids', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('readA'), (input) => ctx.host.read('/a'));
        ctx.tool(_spec('readB'), (input) => ctx.host.read('/b'));
      });
      final replies = <Map<String, Object?>>[];
      final callA = runtime.handle({
        'kind': 'call',
        'id': 'ca',
        'tool': 'readA',
      }, replies.add);
      final callB = runtime.handle({
        'kind': 'call',
        'id': 'cb',
        'tool': 'readB',
      }, replies.add);

      final requests = replies
          .where((m) => m['kind'] == hostRequestFrameKind)
          .toList();
      expect(requests, hasLength(2));
      final reqA = requests.firstWhere(
        (m) => (m['args'] as Map)['path'] == '/a',
      );
      final reqB = requests.firstWhere(
        (m) => (m['args'] as Map)['path'] == '/b',
      );
      expect(reqA['id'], isNot(reqB['id']));

      // Reply out of order: B first, then A.
      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': reqB['id'],
        'result': 'B',
      }, replies.add);
      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': reqA['id'],
        'result': 'A',
      }, replies.add);
      await callA;
      await callB;

      expect(
        replies.where((m) => m['kind'] == callResultFrameKind),
        containsAll(<Map<String, Object?>>[
          {'kind': 'call.result', 'id': 'ca', 'output': 'A'},
          {'kind': 'call.result', 'id': 'cb', 'output': 'B'},
        ]),
      );
    });
  });

  group('ExtensionRuntime process/net host client', () {
    test(
      'processStart sends process.start and returns a ProcessHandle',
      () async {
        final runtime = ExtensionRuntime((ctx) {
          ctx.tool(
            _spec('spawn'),
            (input) => ctx.host.processStart(
              const ['dart', 'language-server'],
              id: 'lsp',
              envAllow: const ['TOKEN'],
              cwd: '/data',
            ),
          );
        });
        final replies = <Map<String, Object?>>[];
        final call = runtime.handle({
          'kind': 'call',
          'id': 'p1',
          'tool': 'spawn',
        }, replies.add);

        final request = replies.firstWhere(
          (m) => m['kind'] == hostRequestFrameKind,
        );
        expect(request['op'], 'process.start');
        expect(request['args'], {
          'argv': ['dart', 'language-server'],
          'env_allow': ['TOKEN'],
          'id': 'lsp',
          'cwd': '/data',
        });

        await runtime.handle({
          'kind': hostResultFrameKind,
          'id': request['id'],
          'result': {'id': 'proc-1'},
        }, replies.add);
        await call;

        final output =
            replies.firstWhere(
                  (m) => m['kind'] == callResultFrameKind,
                )['output']
                as ProcessHandle;
        expect(output.id, 'proc-1');
      },
    );

    test('processWriteStdin base64-encodes binary data', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('write'), (input) async {
          await ctx.host.processWriteStdin(const ProcessHandle('proc-1'), [
            0,
            1,
            2,
            250,
            251,
          ]);
          return 'done';
        });
      });
      final replies = <Map<String, Object?>>[];
      final call = runtime.handle({
        'kind': 'call',
        'id': 'p2',
        'tool': 'write',
      }, replies.add);

      final request = replies.firstWhere(
        (m) => m['kind'] == hostRequestFrameKind,
      );
      expect(request['op'], 'process.write_stdin');
      // base64 of [0, 1, 2, 250, 251].
      expect(request['args'], {'id': 'proc-1', 'data_b64': 'AAEC+vs='});

      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': request['id'],
        'result': null,
      }, replies.add);
      await call;
    });

    test('processReadStdout decodes base64 data and eof', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(
          _spec('read'),
          (input) => ctx.host.processReadStdout(
            const ProcessHandle('proc-1'),
            maxBytes: 128,
          ),
        );
      });
      final replies = <Map<String, Object?>>[];
      final call = runtime.handle({
        'kind': 'call',
        'id': 'p3',
        'tool': 'read',
      }, replies.add);

      final request = replies.firstWhere(
        (m) => m['kind'] == hostRequestFrameKind,
      );
      expect(request['op'], 'process.read_stdout');
      expect(request['args'], {'id': 'proc-1', 'maxBytes': 128});

      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': request['id'],
        'result': {'data_b64': 'aGk=', 'eof': false},
      }, replies.add);
      await call;

      expect(
        replies.firstWhere((m) => m['kind'] == callResultFrameKind)['id'],
        'p3',
      );
    });

    test('processReadStdout surfaces decoded bytes to the handler', () async {
      Object? captured;
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(_spec('read2'), (input) async {
          final read = await ctx.host.processReadStdout(
            const ProcessHandle('proc-1'),
          );
          captured = read;
          return null;
        });
      });
      final replies = <Map<String, Object?>>[];
      final call = runtime.handle({
        'kind': 'call',
        'id': 'p4',
        'tool': 'read2',
      }, replies.add);
      final request = replies.firstWhere(
        (m) => m['kind'] == hostRequestFrameKind,
      );
      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': request['id'],
        'result': {'data_b64': 'aGVsbG8=', 'eof': true},
      }, replies.add);
      await call;

      expect(captured, isA<ProcessRead>());
      final read = captured! as ProcessRead;
      expect(read.data, [104, 101, 108, 108, 111]);
      expect(read.eof, isTrue);
    });

    test(
      'netRequest round-trips method/url and returns handle + response',
      () async {
        Object? captured;
        final runtime = ExtensionRuntime((ctx) {
          ctx.tool(_spec('get'), (input) async {
            final result = await ctx.host.netRequest(
              'POST',
              'https://api.example.net/v1',
              headers: const {'content-type': 'application/json'},
              body: [1, 2, 3],
              stream: true,
              id: 'req-1',
            );
            captured = result;
            return null;
          });
        });
        final replies = <Map<String, Object?>>[];
        final call = runtime.handle({
          'kind': 'call',
          'id': 'n1',
          'tool': 'get',
        }, replies.add);
        final request = replies.firstWhere(
          (m) => m['kind'] == hostRequestFrameKind,
        );
        expect(request['op'], 'net.request');
        expect(request['args'], {
          'method': 'POST',
          'url': 'https://api.example.net/v1',
          'stream': true,
          'headers': {'content-type': 'application/json'},
          'data_b64': 'AQID',
          'id': 'req-1',
        });
        await runtime.handle({
          'kind': hostResultFrameKind,
          'id': request['id'],
          'result': {
            'id': 'net-1',
            'status': 200,
            'headers': {'content-length': '5'},
          },
        }, replies.add);
        await call;

        final result = captured! as ({NetHandle handle, NetResponse response});
        expect(result.handle.id, 'net-1');
        expect(result.response.status, 200);
        expect(result.response.headers, {'content-length': '5'});
      },
    );

    test(
      'netReadBody decodes base64 and eof; netClose sends the handle',
      () async {
        Object? read;
        final runtime = ExtensionRuntime((ctx) {
          ctx.tool(_spec('body'), (input) async {
            read = await ctx.host.netReadBody(
              const NetHandle('net-1'),
              maxBytes: 64,
            );
            await ctx.host.netClose(const NetHandle('net-1'));
            return null;
          });
        });
        final replies = <Map<String, Object?>>[];
        final call = runtime.handle({
          'kind': 'call',
          'id': 'n2',
          'tool': 'body',
        }, replies.add);

        final readReq = replies.firstWhere(
          (m) =>
              m['kind'] == hostRequestFrameKind &&
              (m['args'] as Map)['maxBytes'] == 64,
        );
        expect(readReq['op'], 'net.read_body');
        await runtime.handle({
          'kind': hostResultFrameKind,
          'id': readReq['id'],
          'result': {'data_b64': 'aGVsbG8=', 'eof': true},
        }, replies.add);

        final closeReq = replies.firstWhere(
          (m) => m['kind'] == hostRequestFrameKind && m['op'] == 'net.close',
        );
        expect(closeReq['args'], {'id': 'net-1'});
        await runtime.handle({
          'kind': hostResultFrameKind,
          'id': closeReq['id'],
          'result': null,
        }, replies.add);
        await call;

        final r = read! as NetRead;
        expect(r.data, [104, 101, 108, 108, 111]);
        expect(r.eof, isTrue);
      },
    );

    test(
      'a denied process call surfaces HostCallException forbidden',
      () async {
        final runtime = ExtensionRuntime((ctx) {
          ctx.tool(_spec('denied'), (input) async {
            try {
              await ctx.host.processStart(const ['x']);
              return 'no';
            } on HostCallException catch (e) {
              return 'err:${e.code}';
            }
          });
        });
        final replies = <Map<String, Object?>>[];
        final call = runtime.handle({
          'kind': 'call',
          'id': 'p5',
          'tool': 'denied',
        }, replies.add);
        final request = replies.firstWhere(
          (m) => m['kind'] == hostRequestFrameKind,
        );
        await runtime.handle({
          'kind': hostErrorFrameKind,
          'id': request['id'],
          'code': 'forbidden',
          'message': 'no permission',
        }, replies.add);
        await call;

        expect(replies.firstWhere((m) => m['kind'] == callResultFrameKind), {
          'kind': 'call.result',
          'id': 'p5',
          'output': 'err:forbidden',
        });
      },
    );

    test('two process handles stay isolated by correlation id', () async {
      final runtime = ExtensionRuntime((ctx) {
        ctx.tool(
          _spec('a'),
          (input) => ctx.host.processReadStdout(const ProcessHandle('pa')),
        );
        ctx.tool(
          _spec('b'),
          (input) => ctx.host.processReadStdout(const ProcessHandle('pb')),
        );
      });
      final replies = <Map<String, Object?>>[];
      final callA = runtime.handle({
        'kind': 'call',
        'id': 'ca',
        'tool': 'a',
      }, replies.add);
      final callB = runtime.handle({
        'kind': 'call',
        'id': 'cb',
        'tool': 'b',
      }, replies.add);
      final requests = replies
          .where((m) => m['kind'] == hostRequestFrameKind)
          .toList();
      final reqA = requests.firstWhere((m) => (m['args'] as Map)['id'] == 'pa');
      final reqB = requests.firstWhere((m) => (m['args'] as Map)['id'] == 'pb');
      expect(reqA['id'], isNot(reqB['id']));

      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': reqB['id'],
        'result': {'data_b64': '', 'eof': true},
      }, replies.add);
      await runtime.handle({
        'kind': hostResultFrameKind,
        'id': reqA['id'],
        'result': {'data_b64': '', 'eof': true},
      }, replies.add);
      await callA;
      await callB;

      final results = replies
          .where((m) => m['kind'] == callResultFrameKind)
          .toList();
      expect(results, hasLength(2));
      expect(results.map((m) => m['id']), containsAll(['ca', 'cb']));
    });
  });

  group('ExtensionRuntime config accessor', () {
    test(
      'loaded (frame) path: a config frame is served by ctx.config',
      () async {
        Object? captured;
        final runtime = ExtensionRuntime((ctx) {
          captured = ctx.config('mcp');
          ctx.tool(_spec('noop'), (input) async => null);
        }, deferRegister: true);
        final replies = <Map<String, Object?>>[];
        await runtime.handle({
          'kind': configFrameKind,
          'block': 'mcp',
          'config': {
            'servers': {
              'issues': {
                'transport': 'stdio',
                'command': ['srv'],
              },
            },
          },
        }, replies.add);
        // The first non-config frame triggers register, which reads the config.
        await runtime.handle({
          'kind': 'call',
          'id': '1',
          'tool': 'noop',
        }, replies.add);

        expect(captured, {
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['srv'],
            },
          },
        });
      },
    );

    test('config returns null for a block the host never sent', () async {
      Object? captured = 'unset';
      final runtime = ExtensionRuntime((ctx) {
        captured = ctx.config('mcp');
      });
      await runtime.handle({
        'kind': configFrameKind,
        'block': 'other',
        'config': {'a': 1},
      }, (_) {});

      expect(captured, isNull);
    });

    test('deferred runtime registers only after the config frame', () async {
      final seen = <Object?>[];
      final runtime = ExtensionRuntime((ctx) {
        seen.add(ctx.config('mcp'));
        ctx.tool(_spec('echo'), (input) async => input['value']);
      }, deferRegister: true);
      final replies = <Map<String, Object?>>[];

      // Before any frame the extension has not registered.
      expect(runtime.toolNames, isEmpty);

      await runtime.handle({
        'kind': configFrameKind,
        'block': 'mcp',
        'config': {'servers': <String, Object?>{}},
      }, replies.add);
      // A config frame alone does not register a deferred runtime.
      expect(runtime.toolNames, isEmpty);

      await runtime.handle({
        'kind': 'call',
        'id': '1',
        'tool': 'echo',
        'input': {'value': 'hi'},
      }, replies.add);

      expect(seen, [
        {'servers': <String, Object?>{}},
      ]);
      expect(replies.single['output'], 'hi');
    });
  });

  group('runExtension (isolate round-trip)', () {
    test('hello then call.result over a real isolate', () async {
      final host = ReceivePort();
      final extension = await Isolate.spawn(_entry, host.sendPort);
      addTearDown(extension.kill);

      final hello = Completer<Map<String, Object?>>();
      final reply = Completer<Map<String, Object?>>();
      SendPort? extensionPort;
      host.listen((Object? message) {
        if (message is! Map<String, Object?>) {
          return;
        }
        if (message['kind'] == 'hello' && !hello.isCompleted) {
          extensionPort = message['port'] as SendPort;
          hello.complete(message);
        } else if (message['kind'] == 'call.result' && !reply.isCompleted) {
          reply.complete(message);
        }
      });

      final greeting = await hello.future;
      expect(greeting['kind'], 'hello');

      extensionPort!.send(<String, Object?>{
        'kind': 'call',
        'id': 'r1',
        'tool': 'echo',
        'input': {'value': 'hi'},
      });

      final result = await reply.future;
      expect(result['id'], 'r1');
      expect(result['output'], 'hi');
    });
  });
}

void _entry(SendPort host) => runExtension(host, (ctx) {
  ctx.tool(_spec('echo'), (input) async => input['value']);
});

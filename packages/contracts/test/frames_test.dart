// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:test/test.dart';

ExtensionManifest _manifest() => ExtensionManifest(
  id: 'weather',
  version: '1.0.0',
  contract: '0.3.0',
  sdk: '3.14.0',
  target: 'linux-x64',
  provides: ExtensionProvides(
    tools: const ['forecast'],
    triggers: const [],
    channels: const [],
    context: const [],
    memoryBackend: false,
    skills: const [],
  ),
  permissions: const [],
  sha256: 'abc',
  signature: 'sig',
);

void main() {
  group('HelloFrame', () {
    test('serializes kind, protocol_version, manifest, and provides', () {
      final frame = HelloFrame(
        kind: helloFrameKind,
        protocolVersion: 1,
        manifest: _manifest(),
        provides: const ['tools', 'memory'],
      );
      final json = frame.toJson();
      expect(json['kind'], 'hello');
      expect(json['protocol_version'], 1);
      expect(json['provides'], ['tools', 'memory']);
      expect((json['manifest'] as Map)['id'], 'weather');
    });

    test('round-trips through JSON', () {
      final original = HelloFrame(
        kind: helloFrameKind,
        manifest: _manifest(),
        provides: const ['tools'],
      );
      final decoded = HelloFrame.fromJson(original.toJson());
      expect(decoded.kind, 'hello');
      expect(decoded.manifest.id, 'weather');
      expect(decoded.provides, ['tools']);
      // The default protocol version is omitted when not set.
      expect(original.toJson().containsKey('protocol_version'), isFalse);
      expect(decoded.protocolVersion, isNull);
    });
  });

  group('CallFrame', () {
    test('serializes kind, id, tool, and input', () {
      final frame = CallFrame(
        kind: callFrameKind,
        id: 'c0',
        tool: 'forecast',
        input: const {'city': 'ZRH'},
      );
      expect(frame.toJson(), {
        'kind': 'call',
        'id': 'c0',
        'tool': 'forecast',
        'input': {'city': 'ZRH'},
      });
    });

    test('round-trips and omits an absent input', () {
      final original = CallFrame(kind: callFrameKind, id: 'c1', tool: 'echo');
      expect(original.toJson().containsKey('input'), isFalse);
      final decoded = CallFrame.fromJson(original.toJson());
      expect(decoded.kind, 'call');
      expect(decoded.id, 'c1');
      expect(decoded.tool, 'echo');
      expect(decoded.input, isNull);
    });
  });

  group('CallResultFrame', () {
    test('serializes kind, id, and output', () {
      final frame = CallResultFrame(
        kind: callResultFrameKind,
        id: 'c0',
        output: 42,
      );
      expect(frame.toJson(), {'kind': 'call.result', 'id': 'c0', 'output': 42});
    });

    test('round-trips a null output by omitting it', () {
      final original = CallResultFrame(kind: callResultFrameKind, id: 'c2');
      expect(original.toJson().containsKey('output'), isFalse);
      final decoded = CallResultFrame.fromJson(original.toJson());
      expect(decoded.id, 'c2');
      expect(decoded.output, isNull);
    });
  });

  group('CallErrorFrame', () {
    test('serializes kind, id, code, and message', () {
      final frame = CallErrorFrame(
        kind: callErrorFrameKind,
        id: 'c0',
        code: 'tool_unavailable',
        message: 'no tool named x',
      );
      expect(frame.toJson(), {
        'kind': 'call.error',
        'id': 'c0',
        'code': 'tool_unavailable',
        'message': 'no tool named x',
      });
    });

    test('round-trips through JSON', () {
      final decoded = CallErrorFrame.fromJson(const {
        'kind': 'call.error',
        'id': 'c9',
        'code': 'failed',
        'message': 'boom',
      });
      expect(decoded.kind, 'call.error');
      expect(decoded.code, 'failed');
      expect(decoded.message, 'boom');
    });
  });

  group('CancelFrame', () {
    test('serializes kind and id', () {
      final frame = CancelFrame(kind: cancelFrameKind, id: 'c0');
      expect(frame.toJson(), {'kind': 'cancel', 'id': 'c0'});
    });

    test('round-trips through JSON', () {
      final decoded = CancelFrame.fromJson(const {
        'kind': 'cancel',
        'id': 'c3',
      });
      expect(decoded.id, 'c3');
    });
  });

  group('EventFrame', () {
    test('wraps a serialized AgentEvent', () {
      final event = RunStarted(
        at: DateTime.parse('2026-10-18T10:00:00Z'),
        runId: 'r1',
        profile: 'test',
      );
      final frame = EventFrame(kind: eventFrameKind, event: event.toJson());
      final json = frame.toJson();
      expect(json['kind'], 'event');
      expect((json['event'] as Map)['type'], 'run.started');
    });

    test('round-trips the wrapped event through AgentEvent.fromJson', () {
      final event = RunStarted(
        at: DateTime.parse('2026-10-18T10:00:00Z'),
        runId: 'r1',
        profile: 'test',
      );
      final decoded = EventFrame.fromJson(
        EventFrame(kind: eventFrameKind, event: event.toJson()).toJson(),
      );
      final roundTripped = AgentEvent.fromJson(decoded.event);
      expect(roundTripped, isA<RunStarted>());
      expect((roundTripped as RunStarted).runId, 'r1');
    });
  });

  group('HostRequestFrame', () {
    test('serializes kind, id, op, and args', () {
      final frame = HostRequestFrame(
        kind: hostRequestFrameKind,
        id: 'h0',
        op: 'read',
        args: const {'path': '/data/a.txt'},
      );
      expect(frame.toJson(), {
        'kind': 'host.request',
        'id': 'h0',
        'op': 'read',
        'args': {'path': '/data/a.txt'},
      });
    });

    test('round-trips and omits an absent args', () {
      final original = HostRequestFrame(
        kind: hostRequestFrameKind,
        id: 'h1',
        op: 'list',
      );
      expect(original.toJson().containsKey('args'), isFalse);
      final decoded = HostRequestFrame.fromJson(original.toJson());
      expect(decoded.kind, 'host.request');
      expect(decoded.id, 'h1');
      expect(decoded.op, 'list');
      expect(decoded.args, isNull);
    });
  });

  group('HostResultFrame', () {
    test('serializes kind, id, and result', () {
      final frame = HostResultFrame(
        kind: hostResultFrameKind,
        id: 'h0',
        result: 'hello',
      );
      expect(frame.toJson(), {
        'kind': 'host.result',
        'id': 'h0',
        'result': 'hello',
      });
    });

    test('round-trips a structured result', () {
      final original = HostResultFrame(
        kind: hostResultFrameKind,
        id: 'h2',
        result: <String, Object?>{'exitCode': 0, 'stdout': 'ok'},
      );
      final decoded = HostResultFrame.fromJson(original.toJson());
      expect(decoded.id, 'h2');
      expect(decoded.result, {'exitCode': 0, 'stdout': 'ok'});
    });

    test('round-trips a null result by omitting it', () {
      final original = HostResultFrame(kind: hostResultFrameKind, id: 'h3');
      expect(original.toJson().containsKey('result'), isFalse);
      final decoded = HostResultFrame.fromJson(original.toJson());
      expect(decoded.result, isNull);
    });
  });

  group('HostErrorFrame', () {
    test('serializes kind, id, code, and message', () {
      final frame = HostErrorFrame(
        kind: hostErrorFrameKind,
        id: 'h0',
        code: 'forbidden',
        message: 'no permission',
      );
      expect(frame.toJson(), {
        'kind': 'host.error',
        'id': 'h0',
        'code': 'forbidden',
        'message': 'no permission',
      });
    });

    test('round-trips through JSON', () {
      final decoded = HostErrorFrame.fromJson(const {
        'kind': 'host.error',
        'id': 'h9',
        'code': 'invalid_path',
        'message': 'path escapes root',
      });
      expect(decoded.kind, 'host.error');
      expect(decoded.code, 'invalid_path');
      expect(decoded.message, 'path escapes root');
    });
  });

  // The process/net ops (ADR-0033) add no frame kind: they reuse the
  // HostRequestFrame/HostResultFrame/HostErrorFrame shapes with new `op`
  // values and JSON `args`/`result`. These tests pin the op-shape wire JSON.
  group('process/net host-call op shapes', () {
    test('process.start request round-trips argv and options', () {
      final original = HostRequestFrame(
        kind: hostRequestFrameKind,
        id: 'h10',
        op: 'process.start',
        args: const {
          'argv': ['dart', 'language-server'],
          'id': 'lsp',
          'env_allow': ['ISSUES_TOKEN'],
          'cwd': '/data',
        },
      );
      final decoded = HostRequestFrame.fromJson(original.toJson());
      expect(decoded.op, 'process.start');
      expect(decoded.args, {
        'argv': ['dart', 'language-server'],
        'id': 'lsp',
        'env_allow': ['ISSUES_TOKEN'],
        'cwd': '/data',
      });
    });

    test('process.read_stdout request carries handle and maxBytes', () {
      final original = HostRequestFrame(
        kind: hostRequestFrameKind,
        id: 'h11',
        op: 'process.read_stdout',
        args: const {'id': 'p1', 'maxBytes': 128},
      );
      final decoded = HostRequestFrame.fromJson(original.toJson());
      expect(decoded.op, 'process.read_stdout');
      expect(decoded.args, {'id': 'p1', 'maxBytes': 128});
    });

    test('process.start result round-trips a base64-free handle id', () {
      final original = HostResultFrame(
        kind: hostResultFrameKind,
        id: 'h10',
        result: <String, Object?>{'id': 'p1'},
      );
      final decoded = HostResultFrame.fromJson(original.toJson());
      expect(decoded.result, {'id': 'p1'});
    });

    test('process.read result carries base64 data and eof', () {
      final original = HostResultFrame(
        kind: hostResultFrameKind,
        id: 'h11',
        result: <String, Object?>{'data_b64': 'aGk=', 'eof': false},
      );
      final decoded = HostResultFrame.fromJson(original.toJson());
      expect(decoded.result, {'data_b64': 'aGk=', 'eof': false});
    });

    test('process.write_stdin request carries base64 data', () {
      final original = HostRequestFrame(
        kind: hostRequestFrameKind,
        id: 'h12',
        op: 'process.write_stdin',
        args: const {'id': 'p1', 'data_b64': 'aGk='},
      );
      final decoded = HostRequestFrame.fromJson(original.toJson());
      expect(decoded.op, 'process.write_stdin');
      expect(decoded.args, {'id': 'p1', 'data_b64': 'aGk='});
    });

    test('net.request request round-trips method, url, and options', () {
      final original = HostRequestFrame(
        kind: hostRequestFrameKind,
        id: 'h20',
        op: 'net.request',
        args: const {
          'method': 'POST',
          'url': 'https://api.example.net/v1',
          'headers': {'content-type': 'application/json'},
          'stream': true,
          'id': 'n1',
        },
      );
      final decoded = HostRequestFrame.fromJson(original.toJson());
      expect(decoded.op, 'net.request');
      expect(decoded.args, {
        'method': 'POST',
        'url': 'https://api.example.net/v1',
        'headers': {'content-type': 'application/json'},
        'stream': true,
        'id': 'n1',
      });
    });

    test('net.request result carries status and headers', () {
      final original = HostResultFrame(
        kind: hostResultFrameKind,
        id: 'h20',
        result: <String, Object?>{
          'id': 'n1',
          'status': 200,
          'headers': {'content-length': '5'},
        },
      );
      final decoded = HostResultFrame.fromJson(original.toJson());
      expect(decoded.result, {
        'id': 'n1',
        'status': 200,
        'headers': {'content-length': '5'},
      });
    });

    test('net.read_body result carries base64 data and eof', () {
      final original = HostResultFrame(
        kind: hostResultFrameKind,
        id: 'h21',
        result: <String, Object?>{'data_b64': 'aGVsbG8=', 'eof': true},
      );
      final decoded = HostResultFrame.fromJson(original.toJson());
      expect(decoded.result, {'data_b64': 'aGVsbG8=', 'eof': true});
    });

    test('net.close and process.kill requests round-trip the handle', () {
      final netClose = HostRequestFrame.fromJson(
        HostRequestFrame(
          kind: hostRequestFrameKind,
          id: 'h22',
          op: 'net.close',
          args: const {'id': 'n1'},
        ).toJson(),
      );
      expect(netClose.op, 'net.close');
      expect(netClose.args, {'id': 'n1'});

      final procKill = HostRequestFrame.fromJson(
        HostRequestFrame(
          kind: hostRequestFrameKind,
          id: 'h13',
          op: 'process.kill',
          args: const {'id': 'p1'},
        ).toJson(),
      );
      expect(procKill.op, 'process.kill');
      expect(procKill.args, {'id': 'p1'});
    });
  });
}

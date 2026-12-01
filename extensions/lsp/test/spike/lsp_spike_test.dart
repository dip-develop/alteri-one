// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// T17 spike: drive a real `dart language-server` over stdio and record the
/// transport facts the M7 design depends on (docs/plan/M7.md, Step 1):
///
///  * framing is `Content-Length`-prefixed JSON-RPC 2.0 (LSP 3.18);
///  * the negotiated position encoding (UTF-8 when the server advertises it in
///    `initialize` capabilities, otherwise the UTF-16 default);
///  * the diagnostics source: pull (`textDocument/diagnostic`) when the server
///    advertises `diagnosticProvider`, otherwise pushed
///    `textDocument/publishDiagnostics`.
///
/// The test uses `dart:io` because it is a test harness; the production
/// extension must not (extensions/AGENTS.md, spec section 28.2). It skips
/// cleanly when the `dart` binary is unavailable so CI without the SDK still
/// passes. Findings are recorded in `docs/spikes/m7-lsp.md`.
void main() {
  test(
    'spike: real dart language-server handshake, encoding, diagnostics',
    () async {
      final dart = _resolveDart();
      if (dart == null) {
        markTestSkipped(
          'dart language-server not available in this environment',
        );
        return;
      }

      final workspace = await Directory.systemTemp.createTemp('m7_lsp_spike');
      addTearDown(() => workspace.delete(recursive: true));
      await File('${workspace.path}/pubspec.yaml')
          .writeAsString('name: lsp_spike\nenvironment:\n  sdk: ^3.14.0\n');
      final sourceFile = File('${workspace.path}/main.dart');
      await sourceFile.writeAsString('void main() {\n  var x = ;\n}\n');

      final server = await _LspServer.start(dart);
      addTearDown(server.kill);

      final init = await server.request('initialize', {
        'processId': pid,
        'rootUri': workspace.uri.toString(),
        'capabilities': {
          'textDocument': {
            'diagnostic': {'dynamicRegistration': true},
          },
          'general': {
            'positionEncodings': ['utf-8', 'utf-16'],
          },
        },
      });
      expect(init, isNotNull, reason: 'initialize got no response');

      final capabilities = (init!['result'] as Map).cast<String, dynamic>();
      final serverCaps = (capabilities['capabilities'] as Map)
          .cast<String, dynamic>();
      final advertised = (serverCaps['positionEncoding'] as String?)
          ?.toLowerCase();
      final negotiated = (advertised == 'utf-8' || advertised == 'utf8')
          ? 'utf-8'
          : 'utf-16';
      // ignore: avoid_print
      print(
        'SPIKE positionEncoding advertised=$advertised negotiated=$negotiated',
      );
      expect(negotiated, anyOf('utf-8', 'utf-16'));
      if (negotiated == 'utf-8') {
        expect(advertised, anyOf('utf-8', 'utf8'));
      }

      server.notify('initialized', {});
      server.notify('textDocument/didOpen', {
        'textDocument': {
          'uri': sourceFile.uri.toString(),
          'languageId': 'dart',
          'version': 1,
          'text': await sourceFile.readAsString(),
        },
      });

      final pullSupported = serverCaps['diagnosticProvider'] != null;
      // ignore: avoid_print
      print('SPIKE diagnosticProvider(pull)=$pullSupported');

      var diagnosticsSource = pullSupported ? 'pull' : 'push';
      if (pullSupported) {
        await server.request('textDocument/diagnostic', {
          'textDocument': {'uri': sourceFile.uri.toString()},
        });
      }

      final pushed = await server.waitFor(
        (m) => m['method'] == 'textDocument/publishDiagnostics',
        const Duration(seconds: 15),
      );
      if (pushed == null && pullSupported) diagnosticsSource = 'none';
      // ignore: avoid_print
      print('SPIKE diagnosticsSource=$diagnosticsSource');
      expect(diagnosticsSource, isNot('none'));

      if (pushed != null) {
        final params = (pushed['params'] as Map).cast<String, dynamic>();
        final diagnostics = (params['diagnostics'] as List)
            .cast<Map<String, dynamic>>();
        // ignore: avoid_print
        print(
          'SPIKE pushed ${diagnostics.length} diagnostic(s) for '
          '${params['uri']}',
        );
        expect(diagnostics, isNotEmpty);
      }

      server.notify('shutdown', {});
      server.notify('exit', {});
    },
  );
}

String? _resolveDart() {
  final resolved = Platform.resolvedExecutable;
  if (resolved.isNotEmpty && File(resolved).existsSync()) return resolved;
  const candidates = ['/opt/dart-sdk/bin/dart', 'dart'];
  for (final candidate in candidates) {
    if (candidate == 'dart' || File(candidate).existsSync()) return candidate;
  }
  return null;
}

class _LspServer {
  new(this._process) {
    _process.stdout
        .transform(utf8.decoder)
        .transform(const _FrameStream())
        .listen(_dispatch);
    _process.stderr.transform(utf8.decoder).listen(stderr.write);
  }

  final Process _process;
  final _pending = <int, Completer<Map<String, dynamic>?>>{};
  final _messages = <Map<String, dynamic>>[];
  final _waiters = <void Function(Map<String, dynamic>)>[];
  var _nextId = 0;

  static Future<_LspServer> start(String dart) async {
    final process = await Process.start(dart, ['language-server']);
    return _LspServer(process);
  }

  Future<Map<String, dynamic>?> request(
    String method,
    Map<String, dynamic> params,
  ) {
    final id = ++_nextId;
    final completer = Completer<Map<String, dynamic>?>();
    _pending[id] = completer;
    _send({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params});
    return completer.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        _pending.remove(id);
        return null;
      },
    );
  }

  void notify(String method, Map<String, dynamic> params) =>
      _send({'jsonrpc': '2.0', 'method': method, 'params': params});

  Future<Map<String, dynamic>?> waitFor(
    bool Function(Map<String, dynamic>) predicate,
    Duration timeout,
  ) async {
    for (final message in _messages.reversed) {
      if (predicate(message)) return message;
    }
    final completer = Completer<Map<String, dynamic>?>();
    void waiter(Map<String, dynamic> message) {
      if (predicate(message) && !completer.isCompleted) {
        completer.complete(message);
      }
    }

    _waiters.add(waiter);
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete();
    });
    final result = await completer.future;
    timer.cancel();
    _waiters.remove(waiter);
    return result;
  }

  void _send(Map<String, dynamic> message) {
    final body = utf8.encode(jsonEncode(message));
    _process.stdin
      ..add('Content-Length: ${body.length}\r\n\r\n'.codeUnits)
      ..add(body);
  }

  void _dispatch(Map<String, dynamic> message) {
    _messages.add(message);
    final id = message['id'];
    if (id is int && _pending.containsKey(id)) {
      _pending.remove(id)!.complete(message);
      return;
    }
    for (final waiter in List.of(_waiters)) {
      waiter(message);
    }
  }

  Future<void> kill() async {
    try {
      _process.kill();
    } on Object {
      // already gone
    }
  }
}

/// Decodes the LSP `Content-Length` framing into JSON-RPC message maps.
class _FrameStream extends StreamTransformerBase<String, Map<String, dynamic>> {
  const new();

  @override
  Stream<Map<String, dynamic>> bind(Stream<String> stream) {
    final buffer = StringBuffer();
    final controller = StreamController<Map<String, dynamic>>();
    stream.listen(
      (chunk) {
        buffer.write(chunk);
        _drain(buffer, controller);
      },
      onDone: controller.close,
      onError: controller.addError,
    );
    return controller.stream;
  }

  void _drain(StringBuffer buffer, StreamController<Map<String, dynamic>> out) {
    while (true) {
      final text = buffer.toString();
      final headerEnd = text.indexOf('\r\n\r\n');
      if (headerEnd < 0) return;
      final header = text.substring(0, headerEnd);
      var length = -1;
      for (final line in header.split('\r\n')) {
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        if (line.substring(0, colon).trim().toLowerCase() == 'content-length') {
          length = int.tryParse(line.substring(colon + 1).trim()) ?? -1;
        }
      }
      if (length < 0) return;
      final bodyStart = headerEnd + 4;
      if (text.length < bodyStart + length) return;
      final body = text.substring(bodyStart, bodyStart + length);
      buffer.clear();
      buffer.write(text.substring(bodyStart + length));
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) out.add(decoded);
    }
  }
}

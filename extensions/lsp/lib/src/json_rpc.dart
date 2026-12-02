// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_sdk/alteri_one_sdk.dart';

// The client takes named parameters that differ from the private field names, so
// initializing formals cannot be used.
// ignore_for_file: prefer_initializing_formals

/// Receives the `params` of a `$/progress` notification.
///
/// Progress is not passed to the model; the lifecycle writes it to the journal
/// (docs/spec/integrations-lsp-mcp.md, section 28.2 step 7).
typedef ProgressSink = void Function(Map<String, Object?> params);

/// Receives a human-readable description of a malformed frame or protocol error.
///
/// A malformed frame never throws to the request caller and never stops the read
/// pump; it is reported here and the pump continues with the next frame.
typedef ProtocolErrorSink = void Function(String message);

/// Receives a notification that the read pump ended, for example because the
/// server process closed its stdout or the read failed.
///
/// The lifecycle uses this to detect a crash and apply backoff
/// (docs/spec/integrations-lsp-mcp.md §28.2 step 5). It fires once, when the
/// pump stops; the process itself is owned and killed by the lifecycle.
typedef ClosedSink = void Function();

/// Receives every server notification other than `$/progress` (which has its
/// own [ProgressSink]).
///
/// The lifecycle uses this to cache `textDocument/publishDiagnostics`
/// (docs/spec/integrations-lsp-mcp.md §28.2 step 4).
typedef NotificationSink = void Function(
  String method,
  Map<String, Object?> params,
);

/// Thrown by [JsonRpcClient.request] when the server replies with a JSON-RPC
/// `error` object.
final class JsonRpcException implements Exception {
  /// Creates the error with the JSON-RPC [code] and [message].
  const new(this.code, this.message);

  /// The JSON-RPC error code, for example `-32601` (method not found).
  final int code;

  /// The human-readable error message.
  final String message;

  @override
  String toString() => 'JsonRpcException($code: $message)';
}

/// An in-house JSON-RPC 2.0 client over a host process's stdio (ADR-0004,
/// superseded by ADR-0034; docs/spec/integrations-lsp-mcp.md, section 28.2).
///
/// The client owns LSP framing (`Content-Length`-prefixed UTF-8 bodies, tolerating
/// a `Content-Type` header), request/response correlation by integer id,
/// notification send, `$/cancelRequest`, and `$/progress` routing. It speaks only
/// through the host process-call surface ([HostClient.processReadStdout] /
/// [HostClient.processWriteStdin]) and never touches `dart:io`, so the same code
/// runs built-in and loaded (extensions/AGENTS.md).
///
/// A background read pump drains stdout, decodes frames, and dispatches them. The
/// host read is non-blocking, so an empty buffer that is not yet at eof is polled
/// again after [pollInterval].
final class JsonRpcClient {
  /// Creates a client that drives the process [process] through [host].
  new({
    required HostClient host,
    required ProcessHandle process,
    ProgressSink? onProgress,
    ProtocolErrorSink? onError,
    ClosedSink? onClosed,
    NotificationSink? onNotification,
    Duration pollInterval = const Duration(milliseconds: 2),
  }) : _host = host,
       _process = process,
       _onProgress = onProgress,
       _onError = onError,
       _onClosed = onClosed,
       _onNotification = onNotification,
       _pollInterval = pollInterval;

  final HostClient _host;
  final ProcessHandle _process;
  final ProgressSink? _onProgress;
  final ProtocolErrorSink? _onError;
  final ClosedSink? _onClosed;
  final NotificationSink? _onNotification;
  final Duration _pollInterval;

  final List<int> _buffer = <int>[];
  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  var _nextId = 1;
  var _pumpStarted = false;
  var _closed = false;

  /// Sends a request and completes with the response `result`.
  ///
  /// The returned future completes with the server's `result` object, or throws
  /// [JsonRpcException] when the server replies with an `error`. When [timeout]
  /// is given and no response arrives in time, the pending entry is dropped and
  /// the future throws [TimeoutException].
  Future<Map<String, Object?>> request(
    String method,
    Map<String, Object?> params, {
    Duration? timeout,
  }) {
    if (_closed) {
      return Future<Map<String, Object?>>.error(StateError('client is closed'));
    }
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    _ensurePump();
    unawaited(
      _send({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params})
          .catchError((Object e) {
            _failPending(id, 'send failed: $e');
          }),
    );
    if (timeout != null) {
      Timer(timeout, () {
        if (_pending.remove(id) != null) {
          completer.completeError(
            TimeoutException('no response to $method', timeout),
          );
        }
      });
    }
    return completer.future;
  }

  /// Sends a notification (a message without an `id`).
  Future<void> notify(String method, Map<String, Object?> params) {
    _ensurePump();
    return _send({'jsonrpc': '2.0', 'method': method, 'params': params});
  }

  /// Sends `$/cancelRequest` for the in-flight request [id].
  Future<void> cancelRequest(int id) =>
      notify('\$/cancelRequest', <String, Object?>{'id': id});

  /// Stops the read pump and fails any in-flight request.
  ///
  /// The process itself is owned by the lifecycle, which kills it separately.
  void dispose() {
    _closed = true;
    for (final id in _pending.keys.toList()) {
      _failPending(id, 'client disposed');
    }
  }

  void _ensurePump() {
    if (_pumpStarted) return;
    _pumpStarted = true;
    unawaited(_pump());
  }

  Future<void> _pump() async {
    while (!_closed) {
      final ProcessRead read;
      try {
        read = await _host.processReadStdout(_process);
      } on Object catch (e) {
        _report('read_stdout failed: $e');
        break;
      }
      if (read.data.isNotEmpty) {
        _buffer.addAll(read.data);
        _drain();
      }
      if (read.eof) break;
      if (read.data.isEmpty) {
        await Future<void>.delayed(_pollInterval);
      }
    }
    if (!_closed) {
      for (final id in _pending.keys.toList()) {
        _failPending(id, 'stdout closed');
      }
      _onClosed?.call();
    }
  }

  Future<void> _send(Map<String, Object?> message) async {
    await _host.processWriteStdin(_process, _frame(message));
  }

  void _drain() {
    while (true) {
      final separator = _indexOf(_buffer, const [13, 10, 13, 10]);
      if (separator < 0) return;
      final headerBytes = _buffer.sublist(0, separator);
      final int length;
      try {
        length = _parseContentLength(headerBytes);
      } on Object catch (e) {
        _consume(separator + 4);
        _report('malformed header: $e');
        continue;
      }
      final bodyStart = separator + 4;
      if (_buffer.length < bodyStart + length) return;
      final bodyBytes = _buffer.sublist(bodyStart, bodyStart + length);
      _consume(bodyStart + length);
      _dispatchBody(bodyBytes);
    }
  }

  void _dispatchBody(List<int> bodyBytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bodyBytes));
    } on Object catch (e) {
      _report('malformed body: $e');
      return;
    }
    if (decoded is! Map<String, Object?>) {
      _report('message is not a JSON object');
      return;
    }
    final method = decoded['method'];
    // A message with a method is a request or a notification, never a response.
    // A server-initiated request (id + method) must not complete a pending client
    // request even when its id collides with one.
    if (method is String) {
      if (method == '\$/progress') {
        final params = decoded['params'];
        _onProgress?.call(
          params is Map<String, Object?> ? params : <String, Object?>{},
        );
      } else {
        final params = decoded['params'];
        _onNotification?.call(
          method,
          params is Map<String, Object?> ? params : <String, Object?>{},
        );
      }
      // Unknown notifications (publishDiagnostics, $/analyzerStatus, ...) and
      // server-initiated requests are ignored here; the lifecycle caches the
      // ones it needs and no server request is exposed (section 28.2).
      return;
    }
    final id = decoded['id'];
    if (id is int && _pending.containsKey(id)) {
      _complete(id, decoded);
      return;
    }
    // A response (no method) whose id is not pending is dropped silently: a late
    // response after a timeout already removed the pending id, and reporting it
    // would only add error-sink noise. Genuine malformed frames are still
    // reported above.
  }

  void _complete(int id, Map<String, Object?> message) {
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    final error = message['error'];
    if (error is Map) {
      final code = (error['code'] as num?)?.toInt() ?? -32603;
      final text = error['message']?.toString() ?? 'server error';
      completer.completeError(JsonRpcException(code, text));
      return;
    }
    final result = message['result'];
    // A JSON-RPC `result` may be any JSON value; LSP array results
    // (definition, references, symbols, code actions) are wrapped under
    // `items` so the map-typed request contract holds. A scalar or null
    // result completes with an empty map.
    if (result is Map<String, Object?>) {
      completer.complete(result);
    } else if (result is List) {
      completer.complete(<String, Object?>{'items': result});
    } else {
      completer.complete(<String, Object?>{});
    }
  }

  void _failPending(int id, String message) {
    final completer = _pending.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.completeError(StateError(message));
    }
  }

  void _consume(int count) {
    _buffer.removeRange(0, count);
  }

  void _report(String message) => _onError?.call(message);

  static List<int> _frame(Map<String, Object?> message) {
    final body = utf8.encode(jsonEncode(message));
    final header = ascii.encode('Content-Length: ${body.length}\r\n\r\n');
    return <int>[...header, ...body];
  }

  static int _parseContentLength(List<int> headerBytes) {
    final header = ascii.decode(headerBytes);
    for (final line in header.split('\r\n')) {
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      if (line.substring(0, colon).trim().toLowerCase() == 'content-length') {
        final value = int.tryParse(line.substring(colon + 1).trim());
        if (value == null || value < 0) {
          throw FormatException('invalid Content-Length: $line');
        }
        return value;
      }
    }
    throw const FormatException('missing Content-Length');
  }

  static int _indexOf(List<int> haystack, List<int> needle) {
    final last = haystack.length - needle.length;
    for (var i = 0; i <= last; i++) {
      var match = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          match = false;
          break;
        }
      }
      if (match) return i;
    }
    return -1;
  }
}

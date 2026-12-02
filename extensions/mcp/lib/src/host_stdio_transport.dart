// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:mcp_dart/mcp_dart.dart';

// The transport takes named parameters that differ from the private field names,
// so initializing formals cannot be used.
// ignore_for_file: prefer_initializing_formals

/// A client [Transport] that speaks newline-delimited JSON-RPC 2.0 to an MCP
/// server over the host process capability (ADR-0033,
/// docs/spec/integrations-lsp-mcp.md §28.3).
///
/// The production extension must not touch `dart:io`
/// (extensions/AGENTS.md): the child is spawned, written to, read from, and
/// killed only through [HostClient.processStart] / `processWriteStdin` /
/// `processReadStdout` / `processReadStderr` / `processKill`. This is the
/// stdio counterpart of `mcp_dart`'s `StdioClientTransport`, which uses
/// `dart:io.Process` and is therefore unusable in a production extension.
///
/// A background read pump drains stdout, splits newline-delimited frames, and
/// dispatches them through [onmessage]. The host read is non-blocking, so an
/// empty buffer that is not yet at eof is polled again after [pollInterval].
/// stderr is drained and discarded so a chatty server cannot block on a full
/// pipe.
final class HostStdioTransport implements Transport {
  /// Creates a transport that drives the process started with [argv] through
  /// [host].
  ///
  /// [envAllow] names the only environment variables the child receives; the
  /// host resolves each from `${env:...}` and enforces `host.secret:<NAME>`
  /// (M8 Step 7). [id] is the `process:<id>` permission the host checks.
  new({
    required HostClient host,
    required List<String> argv,
    String? id,
    List<String> envAllow = const [],
    String? cwd,
    int maxIncomingMessageBytes = defaultMaxIncomingMessageBytes,
    Duration pollInterval = const Duration(milliseconds: 2),
  }) : _host = host,
       _argv = argv,
       _id = id,
       _envAllow = envAllow,
       _cwd = cwd,
       _maxIncomingMessageBytes = maxIncomingMessageBytes,
       _pollInterval = pollInterval;

  final HostClient _host;
  final List<String> _argv;
  final String? _id;
  final List<String> _envAllow;
  final String? _cwd;
  final int _maxIncomingMessageBytes;
  final Duration _pollInterval;

  final List<int> _buffer = <int>[];
  var _started = false;
  var _closed = false;
  var _pumpStarted = false;
  var _stderrPumpStarted = false;
  ProcessHandle? _process;

  @override
  void Function()? onclose;

  @override
  void Function(Error error)? onerror;

  @override
  void Function(JsonRpcMessage message)? onmessage;

  /// Session id is not applicable to a stdio transport.
  @override
  String? get sessionId => null;

  @override
  Future<void> start() async {
    if (_started) {
      throw StateError('HostStdioTransport already started');
    }
    _started = true;
    _closed = false;
    try {
      _process = await _host.processStart(
        _argv,
        id: _id,
        envAllow: _envAllow,
        cwd: _cwd,
      );
    } on Object catch (e, s) {
      _started = false;
      final error = e is Error ? e : StateError('process start failed: $e');
      _reportError(error);
      Error.throwWithStackTrace(error, s);
    }
    _ensurePumps();
  }

  @override
  Future<void> send(JsonRpcMessage message, {int? relatedRequestId}) async {
    if (!_started || _closed) {
      throw StateError('Cannot send: HostStdioTransport is not running');
    }
    final process = _process;
    if (process == null) {
      throw StateError('Cannot send: no process handle');
    }
    final line = utf8.encode('${jsonEncode(message.toJson())}\n');
    try {
      await _host.processWriteStdin(process, line);
    } on Object catch (e, s) {
      final error = e is Error ? e : StateError('stdin write failed: $e');
      _reportError(error);
      Error.throwWithStackTrace(error, s);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _started = false;
    final process = _process;
    _process = null;
    if (process != null) {
      try {
        await _host.processKill(process);
      } on Object {
        // The host may already have reaped the child; closing is best-effort.
      }
    }
    _buffer.clear();
    onclose?.call();
  }

  void _ensurePumps() {
    if (!_pumpStarted) {
      _pumpStarted = true;
      unawaited(_pump());
    }
    if (!_stderrPumpStarted) {
      _stderrPumpStarted = true;
      unawaited(_stderrPump());
    }
  }

  Future<void> _pump() async {
    while (!_closed) {
      final ProcessRead read;
      final process = _process;
      if (process == null) break;
      try {
        read = await _host.processReadStdout(process);
      } on Object catch (e) {
        _report('read_stdout failed: $e');
        break;
      }
      if (read.data.isNotEmpty) {
        _buffer.addAll(read.data);
        if (_buffer.length > _maxIncomingMessageBytes) {
          _report('incoming message exceeds $_maxIncomingMessageBytes bytes');
          unawaited(close());
          return;
        }
        _drain();
      }
      if (read.eof) break;
      if (read.data.isEmpty) {
        await Future<void>.delayed(_pollInterval);
      }
    }
    if (!_closed) {
      unawaited(close());
    }
  }

  Future<void> _stderrPump() async {
    while (!_closed) {
      final process = _process;
      if (process == null) break;
      final ProcessRead read;
      try {
        read = await _host.processReadStderr(process);
      } on Object {
        break;
      }
      if (read.eof) break;
      if (read.data.isEmpty) {
        await Future<void>.delayed(_pollInterval);
      }
    }
  }

  void _drain() {
    while (true) {
      final newline = _buffer.indexOf(10);
      if (newline < 0) return;
      final lineBytes = _buffer.sublist(0, newline);
      _buffer.removeRange(0, newline + 1);
      if (lineBytes.isEmpty) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(lineBytes));
      } on Object catch (e) {
        _report('malformed frame: $e');
        continue;
      }
      if (decoded is! Map<String, dynamic>) {
        _report('frame is not a JSON object');
        continue;
      }
      final JsonRpcMessage message;
      try {
        message = JsonRpcMessage.fromJson(decoded);
      } on Object catch (e) {
        _report('invalid JSON-RPC message: $e');
        continue;
      }
      try {
        onmessage?.call(message);
      } on Object catch (e) {
        _report('onmessage handler threw: $e');
      }
    }
  }

  void _report(String message) {
    onerror?.call(StateError(message));
  }

  void _reportError(Error error) {
    try {
      onerror?.call(error);
    } on Object {
      // An error in the error handler must not mask the original failure.
    }
  }
}

/// The default maximum byte length of one newline-delimited message, matching
/// `mcp_dart`'s stdio default (10 MiB).
const int defaultMaxIncomingMessageBytes = 10 * 1024 * 1024;

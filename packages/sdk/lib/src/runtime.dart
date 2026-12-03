// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import 'extension.dart';
import 'host_client.dart';

/// Internal cancellation for one in-flight call.
///
/// The SDK handler signature ([ToolHandler]) takes no token, so cancellation is
/// observed at the dispatch boundary: a cancelled call's result is dropped and
/// never sent back to the host.
final class _CancelToken {
  bool _cancelled = false;

  /// Whether cancellation was requested.
  bool get isCancelled => _cancelled;

  /// Requests cancellation.
  void cancel() => _cancelled = true;
}

/// Collects an extension's registrations and dispatches host frames.
///
/// Not exported from `alteri_one_sdk.dart`; it is the engine behind
/// [runExtension] and is exercised directly by the package tests.
final class ExtensionRuntime {
  /// Builds the runtime by running [register] against a fresh context.
  ///
  /// When [deferRegister] is `true` (loaded mode, M8 Step 4), [register] runs
  /// on the first non-`config` frame instead of immediately: the host delivers
  /// every `config` block before any `call`, so the extension reads its
  /// configuration in `register`. An older host that sends no `config` frame
  /// still registers on the first `call` (backward compatible).
  new(void Function(ExtensionContext) register, {bool deferRegister = false})
    : _register = register {
    _context = _Context(this);
    if (!deferRegister) _registerNow();
  }

  final void Function(ExtensionContext) _register;
  final Map<String, Object?> _config = <String, Object?>{};
  bool _registered = false;
  late final _Context _context;

  void _registerNow() {
    if (_registered) return;
    _registered = true;
    _register(_context);
  }

  final Map<String, ToolHandler> _tools = <String, ToolHandler>{};
  final Map<StateTopic, OnEvent> _observers = <StateTopic, OnEvent>{};
  final Map<String, _CancelToken> _inflight = <String, _CancelToken>{};

  /// The host-call channel the context exposes as `ctx.host` (ADR-0030).
  final _FrameHostClient _host = _FrameHostClient();

  /// The memory backend handle, if the extension provided one.
  MemoryBackendHandle? memoryBackend;

  /// Canonical names of the registered tools, in registration order.
  Iterable<String> get toolNames => _tools.keys;

  /// Topics the extension registered an observer for.
  Iterable<StateTopic> get observedTopics => _observers.keys;

  /// Handles one host frame, sending any reply through [reply].
  ///
  /// A [CallFrame] runs the named tool and replies [CallResultFrame] or
  /// [CallErrorFrame]; a [CancelFrame] cancels the in-flight call with the same
  /// id. A [HostResultFrame]/[HostErrorFrame] completes the pending
  /// host-call with the same id (ADR-0030). Unknown kinds are ignored so a
  /// newer host does not break an older extension. The frame arrives as a raw
  /// JSON map and is parsed into the typed schemantic model (ADR-0022).
  Future<void> handle(
    Map<String, Object?> frame,
    void Function(Map<String, Object?>) reply,
  ) async {
    _host._bind(reply);
    final kind = frame['kind'];
    if (kind == configFrameKind) {
      final config = ConfigFrame.fromJson(frame);
      _config[config.block] = config.config ?? const <String, Object?>{};
      return;
    }
    // A deferred runtime registers on the first non-config frame, by which
    // point every config block the host sent has been stored (M8 Step 4).
    _registerNow();
    switch (kind) {
      case callFrameKind:
        await _call(CallFrame.fromJson(frame), reply);
      case cancelFrameKind:
        _inflight[CancelFrame.fromJson(frame).id]?.cancel();
      case hostResultFrameKind:
        final result = HostResultFrame.fromJson(frame);
        _host.completeResult(result.id, result.result);
      case hostErrorFrameKind:
        final error = HostErrorFrame.fromJson(frame);
        _host.completeError(error.id, error.code, error.message);
      default:
        break;
    }
  }

  Future<void> _call(
    CallFrame frame,
    void Function(Map<String, Object?>) reply,
  ) async {
    final id = frame.id;
    final name = frame.tool;
    final handler = _tools[name];
    if (handler == null) {
      reply(
        CallErrorFrame(
          kind: callErrorFrameKind,
          id: id,
          code: 'tool_unavailable',
          message: 'no tool named $name',
        ).toJson(),
      );
      return;
    }
    final input = frame.input ?? const <String, Object?>{};
    final token = _CancelToken();
    _inflight[id] = token;
    final Object? output;
    try {
      output = await handler(input);
    } catch (e) {
      if (!token.isCancelled) {
        reply(
          CallErrorFrame(
            kind: callErrorFrameKind,
            id: id,
            code: 'failed',
            message: '$e',
          ).toJson(),
        );
      }
      _inflight.remove(id);
      return;
    }
    _inflight.remove(id);
    if (token.isCancelled) {
      return;
    }
    reply(
      CallResultFrame(
        kind: callResultFrameKind,
        id: id,
        output: output,
      ).toJson(),
    );
  }
}

/// The [ExtensionContext] handed to an extension's `register`.
final class _Context implements ExtensionContext {
  new(this._runtime);

  final ExtensionRuntime _runtime;

  @override
  void tool(ToolSpec spec, ToolHandler handler) =>
      _runtime._tools[spec.name] = handler;

  @override
  void observe(StateTopic topic, OnEvent handler) =>
      _runtime._observers[topic] = handler;

  @override
  void provideMemoryBackend(MemoryBackendHandle backend) =>
      _runtime.memoryBackend = backend;

  @override
  Object? config(String block) => _runtime._config[block];

  // Loaded extensions have no per-run workspace root in the MVP: the AOT
  // module is registered before any run and the frame protocol carries no
  // root. Return null (fail-closed) so a loaded LSP extension refuses rather
  // than guessing a root.
  @override
  String? workspaceRoot() => null;

  @override
  HostClient get host => _runtime._host;
}

/// The loaded-mode [HostClient]: it sends a [HostRequestFrame] over the host
/// [SendPort] and completes the pending request when the matching
/// [HostResultFrame]/[HostErrorFrame] arrives (ADR-0030).
///
/// The reply sink is bound on every [ExtensionRuntime.handle] call; a host-call
/// is only ever made from inside a tool handler, which runs within `handle`, so
/// the sink is set before a request is sent. The pending map supports concurrent
/// calls: each request has its own correlation id.
final class _FrameHostClient implements HostClient {
  void Function(Map<String, Object?>)? _send;
  int _nextId = 0;
  final Map<String, Completer<Object?>> _pending =
      <String, Completer<Object?>>{};

  void _bind(void Function(Map<String, Object?>) send) {
    _send = send;
  }

  void completeResult(String id, Object? result) {
    _pending.remove(id)?.complete(result);
  }

  void completeError(String id, String code, String message) {
    _pending.remove(id)?.completeError(HostCallException(code, message));
  }

  Future<Object?> _request(String op, Map<String, Object?> args) {
    final send = _send;
    if (send == null) {
      return Future.error(
        const HostCallException('failed', 'host channel is not ready'),
      );
    }
    final id = 'h${_nextId++}';
    final completer = Completer<Object?>();
    _pending[id] = completer;
    send(
      HostRequestFrame(
        kind: hostRequestFrameKind,
        id: id,
        op: op,
        args: args,
      ).toJson(),
    );
    return completer.future;
  }

  @override
  Future<String> read(String path) async =>
      await _request('read', {'path': path}) as String;

  @override
  Future<void> write(String path, String content) async {
    await _request('write', {'path': path, 'content': content});
  }

  @override
  Future<void> create(String path, String content) async {
    await _request('create', {'path': path, 'content': content});
  }

  @override
  Future<void> delete(String path) async {
    await _request('delete', {'path': path});
  }

  @override
  Future<List<String>> list(String path) async =>
      (await _request('list', {'path': path}) as List).cast<String>();

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      (await _request('search', {'path': path, 'query': query}) as List)
          .cast<Map<String, Object?>>();

  @override
  Future<Map<String, Object?>> shell(List<String> argv) async =>
      (await _request('shell', {'argv': argv}) as Map).cast<String, Object?>();

  @override
  Future<String> secret(String name) async =>
      await _request('secret', {'name': name}) as String;

  @override
  Future<String> netGet(String uri) async =>
      await _request('netGet', {'uri': uri}) as String;

  @override
  Future<String> memoryStore(Map<String, Object?> draft) async =>
      await _request('memoryStore', {'draft': draft}) as String;

  @override
  Future<List<Map<String, Object?>>> memoryRecall(String query) async =>
      (await _request('memoryRecall', {'query': query}) as List)
          .cast<Map<String, Object?>>();

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) async {
    final args = <String, Object?>{
      'argv': argv,
      'env_allow': envAllow,
      'id': ?id,
      'cwd': ?cwd,
    };
    final result = (await _request('process.start', args) as Map)
        .cast<String, Object?>();
    return ProcessHandle(result['id']! as String);
  }

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) async {
    await _request('process.write_stdin', {
      'id': handle.id,
      'data_b64': base64Encode(data),
    });
  }

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _readProcess('process.read_stdout', handle, maxBytes);

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _readProcess('process.read_stderr', handle, maxBytes);

  Future<ProcessRead> _readProcess(
    String op,
    ProcessHandle handle,
    int maxBytes,
  ) async {
    final result = (await _request(op, {
      'id': handle.id,
      'maxBytes': maxBytes,
    }) as Map).cast<String, Object?>();
    return ProcessRead(
      base64Decode(result['data_b64']! as String),
      result['eof']! as bool,
    );
  }

  @override
  Future<void> processKill(ProcessHandle handle) async {
    await _request('process.kill', {'id': handle.id});
  }

  @override
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  }) async {
    final args = <String, Object?>{
      'method': method,
      'url': url,
      'stream': stream,
      'headers': ?headers,
      if (body != null) 'data_b64': base64Encode(body),
      'id': ?id,
    };
    final result = (await _request('net.request', args) as Map)
        .cast<String, Object?>();
    return (
      handle: NetHandle(result['id']! as String),
      response: NetResponse(
        result['status']! as int,
        (result['headers'] as Map).cast<String, String>(),
      ),
    );
  }

  @override
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536}) async {
    final result = (await _request('net.read_body', {
      'id': handle.id,
      'maxBytes': maxBytes,
    }) as Map).cast<String, Object?>();
    return NetRead(
      base64Decode(result['data_b64']! as String),
      result['eof']! as bool,
    );
  }

  @override
  Future<void> netClose(NetHandle handle) async {
    await _request('net.close', {'id': handle.id});
  }

  @override
  Future<Map<String, Object?>> artifactStore(List<int> data) async =>
      (await _request('artifact.store', {
        'data_b64': base64Encode(data),
      }) as Map).cast<String, Object?>();
}

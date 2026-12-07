// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';

import '../../domain/cancel_token.dart';
import '../../domain/ports/tool_port.dart';
import '../host_api.dart';
import '../run_host_scope.dart';
import 'tool_set.dart';

/// The [ExtensionContext] a personal build hands to each built-in extension's
/// [AlteriOneExtension.register] (docs/spec/extensions.md, section 11.6).
///
/// Built-in extensions run in the build's own isolate, so there is no frame
/// transport: the context collects the declared tools into a [ToolRegistry] the
/// daemon serves directly. The same extension code runs loaded through
/// `runExtension`; only the context differs. Observers and memory backends are
/// collected too, but the observation wiring (M5 Step 12) and the memory
/// backend registry (M5 Step 14) consume them in a later step.
///
/// The host-call surface is [host]: it defaults to a [HostClient] that resolves
/// the current run's real [HostApi] from the ambient [RunHostScope] (ADR-0030),
/// so a built-in extension is served in production without the composition root
/// naming a host at load time. Outside a run (a chat run, or a test that never
/// enters [RunHostScope.run]) the scope is absent and every call is refused
/// (fail-closed).
final class BuiltInExtensionContext implements ExtensionContext {
  /// Creates an empty context with the given [host] and configuration [blocks],
  /// or a run-scoped one.
  ///
  /// [blocks] maps a configuration block name (for example `mcp`) to its
  /// validated JSON map; the composition root builds this context after
  /// `Daemon.load` and the daemon injects the parsed blocks, so a built-in
  /// extension reads its own block through [config] (M8 Step 4; Option B). The
  /// maps are JSON-native only; core objects never reach the extension.
  new({HostClient? host, Map<String, Object?> blocks = const {}})
    : _host = host ?? _ScopedHostClient(),
      _blocks = Map.unmodifiable(blocks);

  final List<_BuiltInTool> _tools = <_BuiltInTool>[];
  final Map<StateTopic, OnEvent> _observers = <StateTopic, OnEvent>{};
  final List<MemoryBackendHandle> _memoryBackends = <MemoryBackendHandle>[];
  final HostClient _host;
  final Map<String, Object?> _blocks;

  /// The tools registered so far, as a registry the daemon can serve.
  ToolRegistry get registry => _BuiltInToolRegistry(_tools);

  /// The observers registered so far, keyed by topic.
  Map<StateTopic, OnEvent> get observers => Map.unmodifiable(_observers);

  /// The memory backend handles provided so far.
  List<MemoryBackendHandle> get memoryBackends =>
      List.unmodifiable(_memoryBackends);

  @override
  HostClient get host => _host;

  @override
  void tool(ToolSpec spec, ToolHandler handler) {
    _tools.add(_BuiltInTool(spec, handler));
  }

  @override
  void observe(StateTopic topic, OnEvent handler) {
    _observers[topic] = handler;
  }

  @override
  void provideMemoryBackend(MemoryBackendHandle backend) {
    _memoryBackends.add(backend);
  }

  @override
  Object? config(String block) => _blocks[block];

  @override
  String? workspaceRoot() => RunHostScope.current?.root;
}

/// A [HostClient] that calls the core [HostApi] directly, with no frame
/// transport (ADR-0030).
///
/// Built-in extensions run in the build's own isolate, so the host-call is a
/// direct method call rather than a `host.request` frame. The JSON mapping is
/// the same as the loaded path: [HostApi.dispatch] returns JSON-native values
/// only, so no core object leaks to the extension. Exportable so the generated
/// entry point can wrap an extension's [HostApi].
final class HostApiClient implements HostClient {
  /// Creates the client over [api].
  new(this._api);

  final HostApi _api;

  /// Runs [op] and maps a core host-call exception to a [HostCallException], so
  /// a built-in extension sees the same error type as a loaded one (ADR-0030).
  Future<Object?> _invoke(String op, Map<String, Object?> args) async {
    try {
      return await _api.dispatch(op, args);
    } on HostCallForbidden catch (error) {
      throw HostCallException('forbidden', error.permission);
    } on InvalidPathException catch (error) {
      throw HostCallException('invalid_path', error.path);
    } on InvalidRequestException catch (error) {
      throw HostCallException('invalid_request', error.message);
    } on ShellRejectedException catch (error) {
      throw HostCallException('invalid_request', error.message);
    } on Object catch (error) {
      throw HostCallException('failed', '$error');
    }
  }

  @override
  Future<String> read(String path) async =>
      await _invoke('read', {'path': path}) as String;

  @override
  Future<void> write(String path, String content) async {
    await _invoke('write', {'path': path, 'content': content});
  }

  @override
  Future<void> create(String path, String content) async {
    await _invoke('create', {'path': path, 'content': content});
  }

  @override
  Future<void> delete(String path) async {
    await _invoke('delete', {'path': path});
  }

  @override
  Future<List<String>> list(String path) async =>
      (await _invoke('list', {'path': path}) as List).cast<String>();

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      (await _invoke('search', {'path': path, 'query': query}) as List)
          .cast<Map<String, Object?>>();

  @override
  Future<Map<String, Object?>> shell(List<String> argv) async =>
      (await _invoke('shell', {'argv': argv}) as Map).cast<String, Object?>();

  @override
  Future<String> secret(String name) async =>
      await _invoke('secret', {'name': name}) as String;

  @override
  Future<String> netGet(String uri) async =>
      await _invoke('netGet', {'uri': uri}) as String;

  @override
  Future<String> memoryStore(Map<String, Object?> draft) async =>
      await _invoke('memoryStore', {'draft': draft}) as String;

  @override
  Future<List<Map<String, Object?>>> memoryRecall(String query) async =>
      (await _invoke('memoryRecall', {'query': query}) as List)
          .cast<Map<String, Object?>>();

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) async {
    final result = (await _invoke('process.start', {
      'argv': argv,
      'env_allow': envAllow,
      'id': ?id,
      'cwd': ?cwd,
    }) as Map).cast<String, Object?>();
    return ProcessHandle(result['id']! as String);
  }

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) async {
    await _invoke('process.write_stdin', {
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
    final result = (await _invoke(op, {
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
    await _invoke('process.kill', {'id': handle.id});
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
    final result = (await _invoke('net.request', {
      'method': method,
      'url': url,
      'stream': stream,
      'headers': ?headers,
      if (body != null) 'data_b64': base64Encode(body),
      'id': ?id,
    }) as Map).cast<String, Object?>();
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
    final result = (await _invoke('net.read_body', {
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
    await _invoke('net.close', {'id': handle.id});
  }

  @override
  Future<Map<String, Object?>> artifactStore(List<int> data) async =>
      (await _invoke('artifact.store', {'data_b64': base64Encode(data)}) as Map)
          .cast<String, Object?>();
}

/// The default [HostClient] of a built-in extension: it resolves the current
/// run's real [HostApi] from the ambient [RunHostScope] on the first host-call
/// and caches it for that scope (ADR-0030).
///
/// Outside a run the scope is absent, so every call is refused (fail-closed).
/// The cache is keyed on the scope object, not the run id: a resumed run keeps
/// the id but gets a new scope. A call whose zone still carries a closed scope
/// (a leaked timed-out continuation) is denied rather than served from the
/// cache.
final class _ScopedHostClient implements HostClient {
  HostClient? _inner;
  RunHostScope? _cachedScope;

  HostClient _client() {
    final scope = RunHostScope.current;
    if (scope == null) return const _DenyHostClient();
    // A continuation can outlive the run body (a timed-out tool call): its zone
    // still carries the scope, but the scope is closed. Never reuse its host.
    if (scope.isClosed) return const _DenyHostClient();
    final cached = _inner;
    if (cached != null && identical(_cachedScope, scope)) return cached;
    final client = HostApiClient(
      scope.factory.build(scope.builtInExtensionId, scope.builtInApproval),
    );
    _inner = client;
    _cachedScope = scope;
    return client;
  }

  @override
  Future<String> read(String path) => _client().read(path);

  @override
  Future<void> write(String path, String content) =>
      _client().write(path, content);

  @override
  Future<void> create(String path, String content) =>
      _client().create(path, content);

  @override
  Future<void> delete(String path) => _client().delete(path);

  @override
  Future<List<String>> list(String path) => _client().list(path);

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) =>
      _client().search(path, query);

  @override
  Future<Map<String, Object?>> shell(List<String> argv) =>
      _client().shell(argv);

  @override
  Future<String> secret(String name) => _client().secret(name);

  @override
  Future<String> netGet(String uri) => _client().netGet(uri);

  @override
  Future<String> memoryStore(Map<String, Object?> draft) =>
      _client().memoryStore(draft);

  @override
  Future<List<Map<String, Object?>>> memoryRecall(String query) =>
      _client().memoryRecall(query);

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) => _client().processStart(argv, id: id, envAllow: envAllow, cwd: cwd);

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) =>
      _client().processWriteStdin(handle, data);

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _client().processReadStdout(handle, maxBytes: maxBytes);

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _client().processReadStderr(handle, maxBytes: maxBytes);

  @override
  Future<void> processKill(ProcessHandle handle) =>
      _client().processKill(handle);

  @override
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  }) => _client().netRequest(
    method,
    url,
    headers: headers,
    body: body,
    stream: stream,
    id: id,
  );

  @override
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536}) =>
      _client().netReadBody(handle, maxBytes: maxBytes);

  @override
  Future<void> netClose(NetHandle handle) => _client().netClose(handle);

  @override
  Future<Map<String, Object?>> artifactStore(List<int> data) =>
      _client().artifactStore(data);
}

/// The fail-closed [HostClient] a built-in extension gets outside a run (no
/// [RunHostScope]): every call is refused (ADR-0030).
final class _DenyHostClient implements HostClient {
  const new();

  Future<T> _refuse<T>() async =>
      throw const HostCallException('forbidden', 'no host configured');

  @override
  Future<String> read(String path) => _refuse<String>();

  @override
  Future<void> write(String path, String content) => _refuse<void>();

  @override
  Future<void> create(String path, String content) => _refuse<void>();

  @override
  Future<void> delete(String path) => _refuse<void>();

  @override
  Future<List<String>> list(String path) => _refuse<List<String>>();

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) =>
      _refuse<List<Map<String, Object?>>>();

  @override
  Future<Map<String, Object?>> shell(List<String> argv) =>
      _refuse<Map<String, Object?>>();

  @override
  Future<String> secret(String name) => _refuse<String>();

  @override
  Future<String> netGet(String uri) => _refuse<String>();

  @override
  Future<String> memoryStore(Map<String, Object?> draft) => _refuse<String>();

  @override
  Future<List<Map<String, Object?>>> memoryRecall(String query) =>
      _refuse<List<Map<String, Object?>>>();

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) => _refuse<ProcessHandle>();

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) =>
      _refuse<void>();

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _refuse<ProcessRead>();

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _refuse<ProcessRead>();

  @override
  Future<void> processKill(ProcessHandle handle) => _refuse<void>();

  @override
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  }) => _refuse<({NetHandle handle, NetResponse response})>();

  @override
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536}) =>
      _refuse<NetRead>();

  @override
  Future<void> netClose(NetHandle handle) => _refuse<void>();

  @override
  Future<Map<String, Object?>> artifactStore(List<int> data) =>
      _refuse<Map<String, Object?>>();
}

/// The [ToolRegistry] over the tools a [BuiltInExtensionContext] collected.
final class _BuiltInToolRegistry implements ToolRegistry {
  new(this._tools);

  final List<_BuiltInTool> _tools;

  @override
  ToolSet snapshot(String profile) => ToolSet(List.of(_tools));
}

/// One built-in tool: the SDK [ToolHandler] wrapped as a core [ToolPort].
///
/// The SDK handler takes no [CancelToken]; a built-in tool runs in the build's
/// own isolate and is bounded by the agent loop's timeout, so the wrapper drops
/// the token rather than threading it (loaded extensions observe cancellation at
/// the frame boundary, `runExtension`).
final class _BuiltInTool implements ToolPort {
  new(this.spec, this._handler);

  @override
  final ToolSpec spec;

  final ToolHandler _handler;

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) =>
      _handler(input);
}

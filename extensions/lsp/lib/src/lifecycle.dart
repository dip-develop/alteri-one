// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:async';

import 'package:alteri_one_sdk/alteri_one_sdk.dart';

import 'json_rpc.dart';
import 'server_config.dart';

// The lifecycle takes named parameters that differ from the private field names,
// so initializing formals cannot be used.
// ignore_for_file: prefer_initializing_formals

/// The lifecycle state of one language server
/// (docs/spec/integrations-lsp-mcp.md §28.2 step 5).
enum LspServerState {
  /// Started, or startable on the next request.
  idle,

  /// The process is starting and the handshake is in progress.
  starting,

  /// The handshake completed and the server serves requests.
  running,

  /// The server crashed three times and will not restart in this run.
  stopped,
}

/// Reports a server lifecycle state change.
///
/// The extension wires this to the `extensions` state topic; the model never
/// sees it (docs/spec/integrations-lsp-mcp.md §28.1, §28.2 step 5).
typedef LspStateSink = void Function(String serverId, LspServerState state);

/// The negotiated position encoding of a server
/// (docs/spec/integrations-lsp-mcp.md §28.2 step 2).
enum LspPositionEncoding {
  /// UTF-16, the LSP default and what `dart language-server` uses (spike T17).
  utf16,

  /// UTF-8, used only when the server advertises it.
  utf8,
}

/// One language server's lifecycle: process, JSON-RPC framing, document
/// synchronization, diagnostics cache, idle shutdown, and crash backoff
/// (docs/spec/integrations-lsp-mcp.md §28.2).
///
/// The server is started on the first request ([ensureStarted]) and driven only
/// through the host process-call surface ([HostClient.processStart] and the
/// [JsonRpcClient]); it never touches `dart:io`, so the same code runs built-in
/// and loaded (extensions/AGENTS.md). The disk is the source of truth: a
/// document's text is read through [HostClient.read] on open and after each
/// write.
final class LspServer {
  /// Creates the lifecycle for [config] rooted at [root].
  new({
    required LspServerConfig config,
    required HostClient host,
    required String root,
    LspStateSink? onState,
    Duration backoffBase = const Duration(milliseconds: 50),
    Duration requestTimeout = const Duration(seconds: 30),
  }) : _config = config,
       _host = host,
       _root = root,
       _onState = onState,
       _backoffBase = backoffBase,
       _requestTimeout = requestTimeout;

  final LspServerConfig _config;
  final HostClient _host;
  final String _root;
  final LspStateSink? _onState;
  final Duration _backoffBase;
  final Duration _requestTimeout;

  JsonRpcClient? _client;
  ProcessHandle? _process;
  LspServerState _state = LspServerState.idle;
  LspPositionEncoding _encoding = LspPositionEncoding.utf16;
  var _pullDiagnostics = false;
  var _consecutiveCrashes = 0;
  var _stopping = false;
  var _started = false;
  Timer? _idleTimer;
  Timer? _backoffTimer;

  final Map<String, int> _openVersions = <String, int>{};
  final Map<String, List<Map<String, Object?>>> _diagnostics =
      <String, List<Map<String, Object?>>>{};
  final Map<String, Completer<void>> _diagnosticWaiters =
      <String, Completer<void>>{};

  /// The server identifier.
  String get id => _config.id;

  /// The current lifecycle state.
  LspServerState get state => _state;

  /// The negotiated position encoding.
  LspPositionEncoding get encoding => _encoding;

  /// Whether the server supports pull diagnostics.
  bool get pullDiagnostics => _pullDiagnostics;

  /// The cached diagnostics for [path], or an empty list when none arrived.
  List<Map<String, Object?>> diagnosticsFor(String path) =>
      _diagnostics[_uri(path)] ?? const <Map<String, Object?>>[];

  /// Waits up to [timeout] for fresh diagnostics for [path].
  ///
  /// Resolves with the cached diagnostics as soon as a
  /// `textDocument/publishDiagnostics` for the path arrives, or with whatever
  /// is cached when the timeout elapses (docs/spec/integrations-lsp-mcp.md
  /// §28.2 step 4). A pull-diagnostics server is asked first.
  Future<List<Map<String, Object?>>> awaitDiagnostics(
    String path, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final uri = _uri(path);
    if (_pullDiagnostics) {
      try {
        final report = await request('textDocument/diagnostic', {
          'textDocument': {'uri': uri},
        }, timeout: timeout);
        // A pull server answers with the report itself; fold its items into the
        // cache and return them so a pull-only server is not reported as empty.
        final items = report['items'];
        final diagnostics = items is List
            ? items.whereType<Map<String, Object?>>().toList()
            : const <Map<String, Object?>>[];
        _diagnostics[uri] = diagnostics;
        return diagnostics;
      } on Object {
        // Fall through to the cached (possibly pushed) diagnostics.
      }
    }
    final cached = _diagnostics[uri];
    if (cached != null) return cached;
    final completer = Completer<void>();
    _diagnosticWaiters[uri] = completer;
    Timer(timeout, () {
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    _diagnosticWaiters.remove(uri);
    return _diagnostics[uri] ?? const <Map<String, Object?>>[];
  }

  /// Starts the server if needed and completes the LSP handshake.
  ///
  /// Idempotent: a running server is returned as is. A [LspServerState.stopped]
  /// server throws [StateError] and does not restart.
  Future<void> ensureStarted() async {
    if (_state == LspServerState.running) return;
    if (_state == LspServerState.stopped) {
      throw StateError('server ${_config.id} is stopped');
    }
    if (_state == LspServerState.starting) {
      _idleTimer?.cancel();
      return;
    }
    await _start();
  }

  /// Sends a request, starting the server on first use.
  Future<Map<String, Object?>> request(
    String method,
    Map<String, Object?> params, {
    Duration? timeout,
  }) async {
    await ensureStarted();
    _touchIdle();
    final client = _client;
    if (client == null) {
      throw StateError('server ${_config.id} has no client');
    }
    final result = await client.request(
      method,
      params,
      timeout: timeout ?? _requestTimeout,
    );
    // A served request proves the server is stable, so the crash counter resets
    // only here, not on a bare successful start (a start-then-crash loop must
    // still reach `stopped`).
    _consecutiveCrashes = 0;
    return result;
  }

  /// Sends a notification, starting the server on first use.
  Future<void> notify(String method, Map<String, Object?> params) async {
    await ensureStarted();
    _touchIdle();
    final client = _client;
    if (client != null) await client.notify(method, params);
  }

  /// Opens [path] with the disk text on first access, then on each write.
  ///
  /// The first call sends `textDocument/didOpen`; later calls send a full-text
  /// `textDocument/didChange` (docs/spec/integrations-lsp-mcp.md §28.2 step 3).
  Future<void> syncDocument(String path) async {
    final uri = _uri(path);
    final text = await _host.read(path);
    final existing = _openVersions[uri];
    if (existing == null) {
      _openVersions[uri] = 1;
      await notify('textDocument/didOpen', {
        'textDocument': {
          'uri': uri,
          'languageId': _languageId(path),
          'version': 1,
          'text': text,
        },
      });
      return;
    }
    final version = existing + 1;
    _openVersions[uri] = version;
    await notify('textDocument/didChange', {
      'textDocument': {'uri': uri, 'version': version},
      'contentChanges': [
        {'text': text},
      ],
    });
  }

  /// Closes every open document (`textDocument/didClose`) at run end.
  Future<void> closeAllDocuments() async {
    final uris = _openVersions.keys.toList();
    _openVersions.clear();
    final client = _client;
    if (client == null) return;
    for (final uri in uris) {
      await client.notify('textDocument/didClose', {
        'textDocument': {'uri': uri},
      });
    }
  }

  /// Shuts the server down (`shutdown`, then `exit`) and kills the process.
  ///
  /// A stopped or idle server is a no-op. The idle timer is cancelled so a
  /// shutdown is not mistaken for a crash.
  Future<void> shutdown() async {
    _stopping = true;
    _idleTimer?.cancel();
    _backoffTimer?.cancel();
    final client = _client;
    final process = _process;
    _client = null;
    _process = null;
    _openVersions.clear();
    for (final waiter in _diagnosticWaiters.values) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _diagnosticWaiters.clear();
    if (client != null) {
      try {
        await client.request(
          'shutdown',
          const <String, Object?>{},
          timeout: const Duration(seconds: 5),
        );
        await client.notify('exit', const <String, Object?>{});
      } on Object {
        // The server may already be gone; shutdown is best-effort.
      }
      client.dispose();
    }
    if (process != null) {
      try {
        await _host.processKill(process);
      } on Object {
        // Best-effort: the process may have exited on its own.
      }
    }
    _state = LspServerState.idle;
    _started = false;
    _stopping = false;
    _consecutiveCrashes = 0;
    _publish();
  }

  Future<void> _start() async {
    _state = LspServerState.starting;
    _stopping = false;
    _publish();
    final process = await _host.processStart(
      _config.command,
      id: _config.processPermissionId,
      envAllow: _config.envAllow,
      cwd: _root,
    );
    _process = process;
    final client = JsonRpcClient(
      host: _host,
      process: process,
      onProgress: _onProgress,
      onError: _onProtocolError,
      onClosed: _onClosed,
      onNotification: _onNotification,
    );
    _client = client;
    try {
      final result = await client.request('initialize', {
        'processId': null,
        'rootUri': _rootUri,
        'capabilities': {
          'textDocument': {
            'diagnostic': {'dynamicRegistration': true},
            'synchronization': {'dynamicRegistration': true},
          },
          'general': {
            'positionEncodings': ['utf-8', 'utf-16'],
          },
        },
      }, timeout: _requestTimeout);
      _negotiate(result);
      await client.notify('initialized', const <String, Object?>{});
    } on Object catch (e) {
      client.dispose();
      _client = null;
      _process = null;
      if (!_stopping) {
        await _handleCrash(e);
        return;
      }
      rethrow;
    }
    _started = true;
    _state = LspServerState.running;
    _publish();
    _armIdle();
  }

  void _negotiate(Map<String, Object?> initializeResult) {
    final capabilities = initializeResult['capabilities'];
    final caps = capabilities is Map<String, Object?>
        ? capabilities
        : const <String, Object?>{};
    final advertised = (caps['positionEncoding'] as String?)?.toLowerCase();
    _encoding = (advertised == 'utf-8' || advertised == 'utf8')
        ? LspPositionEncoding.utf8
        : LspPositionEncoding.utf16;
    _pullDiagnostics = caps['diagnosticProvider'] != null;
  }

  void _onNotification(String method, Map<String, Object?> params) {
    if (method != 'textDocument/publishDiagnostics') return;
    final uri = params['uri'];
    final diagnostics = params['diagnostics'];
    if (uri is! String) return;
    _diagnostics[uri] = diagnostics is List
        ? diagnostics.whereType<Map<String, Object?>>().toList()
        : <Map<String, Object?>>[];
    final waiter = _diagnosticWaiters.remove(uri);
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  void _onProgress(Map<String, Object?> params) {
    // Progress is not passed to the model; the composition root journals it.
  }

  void _onProtocolError(String message) {
    // A malformed frame never stops the pump; nothing to do here for the MVP.
  }

  void _onClosed() {
    if (_stopping || !_started) return;
    _started = false;
    unawaited(_handleCrash(StateError('server ${_config.id} closed stdout')));
  }

  Future<void> _handleCrash(Object error) async {
    if (_state == LspServerState.stopped) return;
    _consecutiveCrashes++;
    final client = _client;
    final process = _process;
    _client = null;
    _process = null;
    client?.dispose();
    if (process != null) {
      try {
        await _host.processKill(process);
      } on Object {
        // Best-effort.
      }
    }
    if (_consecutiveCrashes >= 3) {
      _state = LspServerState.stopped;
      _publish();
      return;
    }
    _state = LspServerState.idle;
    _publish();
    final delay = _backoffBase * _consecutiveCrashes;
    _backoffTimer?.cancel();
    _backoffTimer = Timer(delay, () {
      if (_state == LspServerState.stopped || _stopping) return;
      unawaited(_start().catchError(_handleCrash));
    });
  }

  void _armIdle() {
    _idleTimer?.cancel();
    final idle = _config.idleShutdown;
    if (idle == null) return;
    _idleTimer = Timer(idle, () {
      if (_state == LspServerState.running) unawaited(shutdown());
    });
  }

  void _touchIdle() {
    if (_state == LspServerState.running) _armIdle();
  }

  String get _rootUri => _uri(_root);

  String _uri(String path) => path.startsWith('file:') ? path : 'file://$path';

  String _languageId(String path) {
    final languages = _config.languages;
    return languages.isNotEmpty ? languages.first : 'text';
  }

  void _publish() => _onState?.call(_config.id, _state);
}

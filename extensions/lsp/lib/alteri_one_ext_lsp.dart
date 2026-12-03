// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// LSP client and code tools for AlteriOne.
///
/// Adds code navigation, diagnostics, and related tools to `task` mode by speaking to
/// language servers. Stricter rules apply: see `docs/spec/integrations-lsp-mcp.md`,
/// section 28.2.
///
/// The extension reaches a server only through the host process capability
/// (ADR-0033) and the in-house [JsonRpcClient]; it never touches `dart:io`, so
/// the same code runs built-in and loaded (extensions/AGENTS.md).
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';

import 'src/lifecycle.dart';
import 'src/plan_store.dart';
import 'src/server_config.dart';
import 'src/workspace_edit.dart';

export 'src/json_rpc.dart';
export 'src/lifecycle.dart';
export 'src/plan_store.dart';
export 'src/server_config.dart';
export 'src/workspace_edit.dart';

/// The `alteri_one_ext_lsp` extension: connects the configured language servers
/// and registers the read-only code tools plus `lsp__apply_edit`
/// (docs/spec/integrations-lsp-mcp.md §28.2).
///
/// The same [register] runs built-in (the build entry point calls it directly)
/// and loaded (through `runExtension`). A server is started on the first request
/// in a workspace; the extension holds one [LspServer] per configured server and
/// one [LspPlanStore] for the run.
final class LspExtension implements AlteriOneExtension {
  /// Creates the extension.
  ///
  /// The servers come from the `lsp` configuration block the host delivers
  /// through `ctx.config('lsp')` at [register] time (M7 Step 7). The workspace
  /// root is read lazily per call from `ctx.workspaceRoot()` (M7 Step 8): it is
  /// run-scoped, so a single instance serves every run and each tool call
  /// resolves the root of the run it executes in. An absent or empty block
  /// registers no tools.
  ///
  /// The constructor is not `const`: the mutable per-registration engine is a
  /// `final` field, and Dart forbids a `const` constructor on a class with a
  /// non-const-initialized field. The instance is still a thin, reusable handle
  /// with no run-scoped state of its own.
  new({LspStateSink? onState}) : _runtime = _Runtime(onState);

  final _Runtime _runtime;

  @override
  void register(ExtensionContext ctx) => _runtime.register(ctx);

  /// Closes every live server. The host calls this when the extension is
  /// drained or the daemon stops (ADR-0033).
  Future<void> close() => _runtime.close();
}

/// The stateful engine behind a const [LspExtension].
///
/// Created once in [register]; it holds the registration context, the live
/// servers, and the plan store. The run-scoped root is not stored: it is read
/// per call from [ExtensionContext.workspaceRoot] so one engine serves a const
/// extension across runs (M7 Step 8).
final class _Runtime {
  new(this._onState);

  final LspStateSink? _onState;

  ExtensionContext? _ctx;
  HostClient? _host;
  LspPlanStore? _plans;
  List<LspServerConfig> _servers = const <LspServerConfig>[];
  final Map<String, LspServer> _live = <String, LspServer>{};

  /// The current run's workspace root, resolved lazily. Throws when called
  /// outside a run that has a root.
  String get _root =>
      _ctx?.workspaceRoot() ?? (throw StateError('no workspace root'));

  /// The server for [id], starting it on first use.
  LspServer _server(String id) {
    final existing = _live[id];
    if (existing != null) return existing;
    final config = _configFor(id);
    final host = _host;
    if (host == null) {
      throw StateError('extension is not registered');
    }
    final server = LspServer(
      config: config,
      host: host,
      root: _root,
      onState: _onState,
    );
    _live[id] = server;
    return server;
  }

  LspServerConfig _configFor(String id) {
    for (final config in _servers) {
      if (config.id == id) return config;
    }
    throw StateError('no lsp server named $id');
  }

  /// The server that handles [path], or the first configured server.
  LspServer _serverForPath(String path) {
    if (_servers.isEmpty) {
      throw StateError('no lsp server configured');
    }
    return _server(_servers.first.id);
  }

  void register(ExtensionContext ctx) {
    _ctx = ctx;
    _host = ctx.host;
    _plans = LspPlanStore();
    final block = ctx.config('lsp');
    _servers = block is Map
        ? parseLspServers(block.cast<String, Object?>())
        : const <LspServerConfig>[];
    if (_servers.isEmpty) return;

    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__diagnostics',
        llmName: 'lsp__diagnostics',
        description:
            'Diagnostics for a file or the workspace from the language server.',
        risk: Risk.read,
      ),
      _diagnostics,
    );
    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__definition',
        llmName: 'lsp__definition',
        description: 'Find the definition of the symbol at a position.',
        risk: Risk.read,
      ),
      _definition,
    );
    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__references',
        llmName: 'lsp__references',
        description: 'Find references to the symbol at a position.',
        risk: Risk.read,
      ),
      _references,
    );
    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__hover',
        llmName: 'lsp__hover',
        description: 'Hover information for the symbol at a position.',
        risk: Risk.read,
      ),
      _hover,
    );
    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__symbols',
        llmName: 'lsp__symbols',
        description: 'Document or workspace symbols.',
        risk: Risk.read,
      ),
      _symbols,
    );
    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__rename_plan',
        llmName: 'lsp__rename_plan',
        description: 'Plan a rename; returns a plan_id and changes nothing.',
        risk: Risk.read,
      ),
      _renamePlan,
    );
    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__code_actions',
        llmName: 'lsp__code_actions',
        description:
            'List code actions; returns a plan_id and applies nothing.',
        risk: Risk.read,
      ),
      _codeActions,
    );
    ctx.tool(
      ToolSpec.defaults(
        name: 'lsp__apply_edit',
        llmName: 'lsp__apply_edit',
        description:
            'Apply a stored edit plan by plan_id; creates a checkpoint.',
        risk: Risk.write,
      ),
      _applyEdit,
    );
  }

  /// Closes every live server.
  Future<void> close() async {
    for (final server in _live.values) {
      try {
        await server.closeAllDocuments();
        await server.shutdown();
      } on Object {
        // Closing is best-effort; one failure must not block the rest.
      }
    }
    _live.clear();
  }

  Future<Object?> _diagnostics(Map<String, Object?> input) async {
    final path = _requirePath(input);
    final server = _serverForPath(path);
    await server.syncDocument(path);
    final diagnostics = await server.awaitDiagnostics(path);
    return <String, Object?>{'path': path, 'diagnostics': diagnostics};
  }

  Future<Object?> _definition(Map<String, Object?> input) async {
    final path = _requirePath(input);
    final server = _serverForPath(path);
    await server.syncDocument(path);
    final result = await server.request('textDocument/definition', {
      'textDocument': {'uri': _uri(path)},
      'position': _position(input),
    });
    return _wrap(path, result);
  }

  Future<Object?> _references(Map<String, Object?> input) async {
    final path = _requirePath(input);
    final server = _serverForPath(path);
    await server.syncDocument(path);
    final result = await server.request('textDocument/references', {
      'textDocument': {'uri': _uri(path)},
      'position': _position(input),
      'context': {'includeDeclaration': true},
    });
    return _wrap(path, result);
  }

  Future<Object?> _hover(Map<String, Object?> input) async {
    final path = _requirePath(input);
    final server = _serverForPath(path);
    await server.syncDocument(path);
    final result = await server.request('textDocument/hover', {
      'textDocument': {'uri': _uri(path)},
      'position': _position(input),
    });
    return _wrap(path, result);
  }

  Future<Object?> _symbols(Map<String, Object?> input) async {
    final path = input['path'] as String?;
    if (path == null) {
      final server = _serverForPath(_root);
      final result = await server.request('workspace/symbol', {
        'query': input['query'] ?? '',
      });
      return <String, Object?>{'symbols': result};
    }
    final server = _serverForPath(path);
    await server.syncDocument(path);
    final result = await server.request('textDocument/documentSymbol', {
      'textDocument': {'uri': _uri(path)},
    });
    return _wrap(path, result);
  }

  Future<Object?> _renamePlan(Map<String, Object?> input) async {
    final path = _requirePath(input);
    final newName = input['newName'];
    if (newName is! String || newName.isEmpty) {
      throw const FormatException('newName must be a non-empty string');
    }
    final server = _serverForPath(path);
    await server.syncDocument(path);
    final result = await server.request('textDocument/rename', {
      'textDocument': {'uri': _uri(path)},
      'position': _position(input),
      'newName': newName,
    });
    final edits = parseWorkspaceEdit(result);
    final planId = await _plans!.store(edits: edits, host: _host!);
    return <String, Object?>{'plan_id': planId, 'files': edits.keys.toList()};
  }

  Future<Object?> _codeActions(Map<String, Object?> input) async {
    final path = _requirePath(input);
    final server = _serverForPath(path);
    await server.syncDocument(path);
    final start = _position(input, 'start');
    final end = _position(input, 'end');
    final result = await server.request('textDocument/codeAction', {
      'textDocument': {'uri': _uri(path)},
      'range': {'start': start, 'end': end},
      'context': {'diagnostics': <Object?>[]},
    });
    // A code action is itself a command or a WorkspaceEdit; the MVP stores the
    // edit when the action carries one, otherwise returns the actions for the
    // model to choose from (it still cannot apply them directly). An array
    // result arrives wrapped under `items` (see JsonRpcClient).
    final actions = result['items'] ?? result['actions'] ?? result;
    final edits = <String, List<LspTextEdit>>{};
    if (actions is List) {
      for (final action in actions) {
        final edit = action is Map ? action['edit'] : null;
        if (edit is Map) {
          for (final entry in parseWorkspaceEdit(
            edit.cast<String, Object?>(),
          ).entries) {
            edits
                .putIfAbsent(entry.key, () => <LspTextEdit>[])
                .addAll(entry.value);
          }
        }
      }
    }
    final planId = await _plans!.store(edits: edits, host: _host!);
    return <String, Object?>{
      'plan_id': planId,
      'actions': actions,
      'files': edits.keys.toList(),
    };
  }

  Future<Object?> _applyEdit(Map<String, Object?> input) async {
    final planId = input['plan_id'];
    if (planId is! String || planId.isEmpty) {
      throw const FormatException('plan_id must be a non-empty string');
    }
    final store = _plans;
    if (store == null) {
      throw StateError('extension is not registered');
    }
    final plan = store.lookup(planId);
    if (plan == null) {
      throw StateError('unknown plan_id $planId');
    }
    final host = _host!;
    // Reject any path outside the workspace root before reading or writing, so
    // host.read is never called on an out-of-root file (the extension's own
    // §28.2 gate, independent of the host's confinement).
    for (final path in plan.edits.keys) {
      if (!_withinRoot(path)) {
        throw StateError('edit outside workspace root: $path');
      }
    }
    // Reject a stale plan: every affected file must still match its recorded
    // hash (docs/spec/integrations-lsp-mcp.md §28.2).
    for (final entry in plan.hashes.entries) {
      final current = hashContent(await host.read(entry.key));
      if (current != entry.value) {
        throw StateError('stale plan $planId: ${entry.key} changed');
      }
    }
    // Apply each file through the host write path so the M6 HostEffectJournal +
    // CheckpointRecorder flush a checkpoint before the first file changes
    // (docs/spec/task-mode.md §29.2).
    final applied = <String>[];
    for (final entry in plan.edits.entries) {
      final content = await host.read(entry.key);
      final updated = applyTextEdits(content, entry.value);
      await host.write(entry.key, updated);
      applied.add(entry.key);
    }
    store.remove(planId);
    return <String, Object?>{'plan_id': planId, 'applied': applied};
  }

  bool _withinRoot(String path) {
    // Normalize away `.`/`..` segments first so a `..`-escaping path cannot
    // pass the prefix test (docs/spec/integrations-lsp-mcp.md §28.2).
    final normalized = _normalizePath(path);
    final root = _normalizePath(_root);
    final rootPrefix = root.endsWith('/') ? root : '$root/';
    return normalized == root || normalized.startsWith(rootPrefix);
  }

  static String _normalizePath(String path) {
    final isAbsolute = path.startsWith('/');
    final segments = <String>[];
    for (final segment in path.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (segments.isNotEmpty && segments.last != '..') {
          segments.removeLast();
        } else if (!isAbsolute) {
          segments.add(segment);
        }
        continue;
      }
      segments.add(segment);
    }
    final joined = segments.join('/');
    return isAbsolute ? '/$joined' : joined;
  }

  static String _requirePath(Map<String, Object?> input) {
    final path = input['path'];
    if (path is! String || path.isEmpty) {
      throw const FormatException('path must be a non-empty string');
    }
    return path;
  }

  static Map<String, Object?> _position(
    Map<String, Object?> input, [
    String key = 'position',
  ]) {
    final value = input[key];
    if (value is Map<String, Object?>) return value;
    final line = input['line'];
    final character = input['character'];
    if (line is int && character is int) {
      return {'line': line, 'character': character};
    }
    throw const FormatException('missing position (line/character)');
  }

  static String _uri(String path) =>
      path.startsWith('file:') ? path : 'file://$path';

  static Object? _wrap(String path, Map<String, Object?> result) =>
      <String, Object?>{'path': path, 'result': result};
}

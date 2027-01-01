// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// M7 Step 9 end-to-end LSP test (docs/plan/M7.md Step 9;
/// docs/spec/integrations-lsp-mcp.md section 28; docs/spec/testing.md
/// section 23).
///
/// A real [Daemon] runs on a temporary `ALTERIONE_HOME` with a scripted fake
/// [LlmPort] (no real model, no external network), a real [AlteriOneClient]
/// talks to it over the bound ephemeral port, and the built-in [LspExtension]
/// connects a real `dart language-server` (a child process) through an explicit
/// [BuiltInExtensionContext] whose [HostApi] grants `process:dart`,
/// `host.secret:PATH`, and `host.fs:<workspace>`. The run exercises the full
/// PolicyGate + agent loop + host-call + journal stack: the model hovers a
/// symbol, plans a rename, applies it (a checkpoint is created and listed), and
/// reads diagnostics.
///
/// The explicit host is required: the run-scoped default
/// [BuiltInExtensionContext] grants only `host.fs` to the `workspace`
/// extension, which would deny `process.start`. Building the context with an
/// explicit [HostApiClient] over a [HostApi] that grants the server's
/// permissions is the production composition for a built-in LSP extension; it
/// changes no production code or run capability.
///
/// The real-server test is soft-skipped when no `dart` executable is found
/// (e2e/AGENTS.md: the real `dart language-server` runs on a schedule). A
/// fake-host variant (the `_withinRoot` gate) and a PolicyGate DENY variant
/// always run, so PRs cover the tool wiring without a real server.
///
/// AOT vs source: under `flutter pub run test` the host is the JIT VM; the
/// built-in path runs the extension in the daemon's own isolate, so no AOT
/// snapshot is needed here (the loaded/AOT parity is the M5 e2e's concern).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart'
    hide RunView, CheckpointView;
import 'package:alteri_one_ext_lsp/alteri_one_ext_lsp.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// Wait-loop budget for daemon progress. `melos run test` runs four packages
/// concurrently and this file drives a real `dart language-server` subprocess,
/// so a few-second budget can observe a still-`queued` run on a loaded host.
const _pollTimeout = Duration(seconds: 60);

/// Framework budget for one test, above [_pollTimeout] so a poll can expire on
/// its own and report which state it expected before `package:test` kills it.
const _testTimeout = Duration(seconds: 120);

/// The input the scripted model sends to `lsp__hover` on the first turn.
///
/// [mainPath] is the absolute path of the project file; the host confines
/// host-calls to the workspace root, so the model uses the absolute path.
Map<String, Object?> _hoverInput(String mainPath) => {
  'path': mainPath,
  'line': 1,
  'character': 6,
};

/// A [LlmPort] scripted for the LSP scenario.
///
/// Turn 1 requests `lsp__hover`; turn 2 requests `lsp__rename_plan`; turn 3
/// reads the `plan_id` out of the rename result and requests `lsp__apply_edit`;
/// turn 4 requests `lsp__diagnostics`; turn 5 returns a final reply so the run
/// completes. Each turn captures the previous turn's tool result the loop feeds
/// back (its value and whether it succeeded).
final class _ScriptedLlm implements LlmPort {
  new(this._mainPath);

  final String _mainPath;

  int _turns = 0;

  /// The value of the `lsp__hover` result.
  Object? hoverResult;

  /// The value of the `lsp__rename_plan` result.
  Object? renameResult;

  /// The value of the `lsp__apply_edit` result.
  Object? applyResult;

  /// The value of the `lsp__diagnostics` result.
  Object? diagnosticsResult;

  /// The error code of the `lsp__apply_edit` result, or `null` on success.
  String? applyError;

  /// Whether every captured tool result succeeded.
  bool get allOk => _allOk;
  bool _allOk = true;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    _turns++;
    switch (_turns) {
      case 1:
        return _call('call-1', 'lsp__hover', _hoverInput(_mainPath));
      case 2:
        _capture(messages, 'call-1', (v) => hoverResult = v);
        return _call('call-2', 'lsp__rename_plan', {
          'path': _mainPath,
          'line': 1,
          'character': 6,
          'newName': 'renamed',
        });
      case 3:
        _capture(messages, 'call-2', (v) => renameResult = v);
        final planId = _planId(renameResult);
        return _call('call-3', 'lsp__apply_edit', {'plan_id': planId});
      case 4:
        _capture(messages, 'call-3', (v) {
          applyResult = v;
        });
        return _call('call-4', 'lsp__diagnostics', {'path': _mainPath});
      case 5:
        _capture(messages, 'call-4', (v) => diagnosticsResult = v);
        return Turn(
          'lsp complete',
          Message.assistant('lsp complete'),
          const [],
        );
      default:
        return Turn(
          'lsp complete',
          Message.assistant('lsp complete'),
          const [],
        );
    }
  }

  Turn _call(String id, String name, Map<String, Object?> input) {
    final call = ToolCall.valid(id: id, name: name, input: input);
    return Turn('', Message.assistant('', [call]), [call]);
  }

  void _capture(
    List<Message> messages,
    String callId,
    void Function(Object?) put,
  ) {
    for (final Message message in messages) {
      for (final ToolResultBlock result in message.toolResults) {
        if (result.callId == callId) {
          put(result.value);
          if (callId == 'call-3') applyError = result.errorCode;
          if (!result.isOk) _allOk = false;
        }
      }
    }
  }

  String _planId(Object? renameResult) {
    final text = renameResult is String
        ? renameResult
        : jsonEncode(renameResult);
    final match = RegExp(r'"plan_id"\s*:\s*"([^"]+)"').firstMatch(text);
    if (match == null) {
      throw StateError('no plan_id in rename result: $text');
    }
    return match.group(1)!;
  }
}

/// A started daemon with the client, paths, temp dirs, and LSP extension.
final class _Rig {
  new({
    required this.daemon,
    required this.client,
    required this.paths,
    required this.home,
    required this.workspace,
    required this.llm,
    required this.context,
  });

  final Daemon daemon;
  final AlteriOneClient client;
  final HomePaths paths;
  final Directory home;
  final Directory workspace;
  final _ScriptedLlm llm;
  final BuiltInExtensionContext context;

  /// The absolute path of the file the run edits.
  String get mainPath => '${workspace.path}/lib/main.dart';
}

void main() {
  group('M7 Step 9 LSP e2e', () {
    test('a task run hovers, plans a rename, applies it, and reads '
        'diagnostics', () async {
      final dart = _resolveDartOrNull();
      if (dart == null) {
        markTestSkipped(
          'no dart executable; real dart language-server skipped',
        );
        return;
      }
      final rig = await _start(dart);
      final runId = await rig.client.createRun(
        profile: 'assistant',
        input: 'rename and diagnose',
      );
      // The registry numbers runs from zero, so the first run of a fresh
      // daemon is `run-0`.
      expect(runId, 'run-0');

      final finished = await _awaitFinished(rig.client, runId);
      expect(finished.state, 'completed');

      // Every tool call ran through the PolicyGate and succeeded.
      expect(rig.llm.allOk, isTrue, reason: 'an LSP tool result failed');

      // The hover result is wrapped in untrusted markers (LSP output is
      // `external` risk with `untrustedOutput`).
      expect(rig.llm.hoverResult, isA<String>());
      expect(rig.llm.hoverResult as String, startsWith('<<<untrusted:'));

      // apply_edit reports the file it changed.
      final applied = rig.llm.applyResult;
      expect(applied, isA<String>());
      expect(applied as String, contains(rig.mainPath));

      // A checkpoint was flushed before the first write and is listed.
      final checkpoints = await _awaitCheckpoints(rig.client, runId);
      expect(checkpoints, isNotEmpty);

      // diagnostics returns a list (possibly empty) for the file. The result is
      // wrapped in untrusted markers (LSP output is untrusted), so unwrap the
      // payload before decoding it.
      expect(rig.llm.diagnosticsResult, isA<String>());
      final wrapped = rig.llm.diagnosticsResult as String;
      final lines = wrapped.split('\n');
      // The untrusted-wrap payload is assumed to be single-line JSON, so
      // dropping the first and last marker lines leaves valid JSON.
      final payload = lines.sublist(1, lines.length - 1).join('\n');
      final report = jsonDecode(payload) as Map<String, Object?>;
      expect(report['diagnostics'], isA<List<Object?>>());
    }, timeout: const Timeout(_testTimeout));

    test('the fake host rejects an edit outside the workspace root', () async {
      final edit = {
        'changes': {
          'file:///etc/passwd': [
            {
              'range': {
                'start': {'line': 0, 'character': 0},
                'end': {'line': 0, 'character': 1},
              },
              'newText': 'x',
            },
          ],
        },
      };
      final host = _FakeLspHost(
        respond: _responder(method: 'textDocument/rename', result: edit),
      );
      host.files['/etc/passwd'] = 'root';
      final context = BuiltInExtensionContext(
        host: host,
        blocks: {'lsp': _fakeLspBlock},
      );
      final ext = LspExtension();
      ext.register(context);
      addTearDown(ext.close);

      final planId = await _runInScope('/ws', () async {
        final output = await context.registry
            .snapshot('assistant')
            .byLlmName('lsp__rename_plan')!
            .call({
              'path': '/ws/main.dart',
              'line': 0,
              'character': 0,
              'newName': 'foo',
            }, CancelToken());
        return (output as Map)['plan_id'] as String;
      });

      await _runInScope('/ws', () async {
        await expectLater(
          context.registry
              .snapshot('assistant')
              .byLlmName('lsp__apply_edit')!
              .call({'plan_id': planId}, CancelToken()),
          throwsA(
            isA<StateError>().having(
              (e) => '$e',
              'message',
              contains('outside workspace root'),
            ),
          ),
        );
      });
      // The out-of-root file was never written.
      expect(host.events.where((e) => e.startsWith('write:')), isEmpty);
    });

    test('a denied write does not change the file', () async {
      final rig = await _start(_resolveDart(), denyWrite: true);
      final runId = await rig.client.createRun(
        profile: 'assistant',
        input: 'rename and diagnose',
      );
      final finished = await _awaitFinished(rig.client, runId);
      // The run still completes (the model gets an error result and replies),
      // but the write never ran.
      expect(finished.state, 'completed');
      expect(rig.llm.applyError, 'denied');
      // The file is unchanged: the deliberate error is still present.
      expect(File(rig.mainPath).readAsStringSync(), contains('var x = ;'));
    }, timeout: const Timeout(_testTimeout));
  });
}

/// Starts a daemon on a temporary `ALTERIONE_HOME` with a small Dart project in
/// a temporary workspace and the built-in [LspExtension] wired to an explicit
/// [HostApi] that grants the server's `process:dart`, `host.secret:PATH`, and
/// `host.fs:<workspace>`.
///
/// [denyWrite] writes a profile whose `write` risk is denied, so
/// `lsp__apply_edit` (default `write` risk) is refused by the PolicyGate.
Future<_Rig> _start(String dart, {bool denyWrite = false}) async {
  final home = await Directory.systemTemp.createTemp('alterione_m7_e2e_');
  final paths = HomePaths.resolve(alterioneHome: home.path);

  final workspace = await Directory.systemTemp.createTemp('alterione_m7_ws_');
  await _writeProject(workspace);

  final configDir = Directory(paths.config)..createSync(recursive: true);
  await File('${configDir.path}/alterione.yaml').writeAsString(
    'lsp:\n'
    '  servers:\n'
    '    dart:\n'
    '      command:\n'
    "        - '$dart'\n"
    '        - language-server\n'
    '      languages:\n'
    '        - dart\n'
    '      root_markers:\n'
    '        - pubspec.yaml\n'
    '      permissions:\n'
    '        - process:dart\n'
    '        - host.secret:PATH\n'
    '      env_allow:\n'
    '        - PATH\n'
    '      start: on_demand\n',
  );

  final profiles = Directory('${paths.config}/profiles');
  await profiles.create(recursive: true);
  await File('${profiles.path}/assistant.yaml').writeAsString(
    'id: assistant\n'
    'model: local\n'
    'prompt: assistant\n'
    'tools: [lsp__hover, lsp__rename_plan, lsp__apply_edit, '
    'lsp__diagnostics]\n'
    'risk_rules:\n'
    '  read: allow\n'
    '  write: ${denyWrite ? 'deny' : 'allow'}\n'
    '  external: allow\n'
    '  destructive: deny\n'
    'workspace:\n'
    '  root: ${workspace.path}\n'
    '  allowed_paths: []\n',
  );

  final daemon = await Daemon.load(
    paths: paths,
    shutdownTimeout: const Duration(milliseconds: 200),
    serverInfo: ServerInfo(
      protocolVersion: 1,
      sdk: '3.14.0',
      capabilities: const ['sse'],
    ),
  );

  final llm = _ScriptedLlm('${workspace.path}/lib/main.dart');

  // The explicit host: the run-scoped default grants only `host.fs` to the
  // `workspace` extension and would deny `process.start`. This [HostApi] grants
  // the server's `process:dart`, `host.secret:PATH` (the secret store maps PATH
  // to the parent's PATH), and `host.fs:<workspace>` so the built-in LSP
  // extension can spawn the server and read/write the project. The `lsp` block
  // is the daemon-injected block after [Daemon.load] (M7 Step 7; Option B).
  final api =
      DaemonHostApiFactory(
        root: workspace.path,
        secrets: _PathSecrets(),
        net: const FailClosedHostNet(),
        memory: const FailClosedMemoryPort(),
        journal: _LazyJournal(),
        transcript: _LazyTranscript(),
        runId: RunId('run-0'),
        process: DaemonHostProcess(),
      ).build(
        'lsp',
        EffectiveApproval(
          EffectivePermissions({
            'process:dart',
            'host.secret:PATH',
            'host.fs:${workspace.path}',
          }),
          const <String>{},
          const <String>{},
        ),
      );
  final context = BuiltInExtensionContext(
    host: HostApiClient(api),
    blocks: {'lsp': daemon.lspBlock},
  );
  final ext = LspExtension();
  ext.register(context);
  addTearDown(ext.close);

  await daemon.start(llm: llm, toolRegistry: context.registry);

  final token = TokenStore(paths.config).loadOrCreate();
  final client = AlteriOneClient(
    baseUrl: Uri.parse('http://127.0.0.1:${daemon.port}'),
    token: token,
  );

  final rig = _Rig(
    daemon: daemon,
    client: client,
    paths: paths,
    home: home,
    workspace: workspace,
    llm: llm,
    context: context,
  );
  addTearDown(() => _teardown(rig));
  return rig;
}

/// Writes a minimal Dart project with a stable symbol and a deliberate error so
/// diagnostics is non-empty.
Future<void> _writeProject(Directory workspace) async {
  final lib = Directory('${workspace.path}/lib')..createSync(recursive: true);
  File('${lib.path}/main.dart').writeAsStringSync(
    'void main() {\n'
    '  var stable = 1;\n'
    '  var x = ;\n'
    '}\n',
  );
  File('${workspace.path}/pubspec.yaml').writeAsStringSync(
    'name: m7app\n'
    'environment:\n'
    '  sdk: ^3.14.0\n',
  );
}

/// A [SecretStore] that resolves `PATH` from the parent environment.
final class _PathSecrets implements SecretStore {
  @override
  Future<String?> read(String name) async =>
      name == 'PATH' ? Platform.environment['PATH'] : null;
}

/// A [JournalPort] that resolves the daemon's journal lazily.
///
/// The [HostApi] is built before [Daemon.start] (which registers the journal),
/// but the journal is only touched on a denied host-call. Resolving it on
/// demand keeps the explicit host buildable before the daemon starts.
final class _LazyJournal implements JournalPort {
  JournalPort _inner() => getIt<JournalPort>();

  @override
  Future<void> hostCallDenied(
    String extensionId,
    String operation,
    String permission,
  ) => _inner().hostCallDenied(extensionId, operation, permission);

  @override
  Future<int> runStarted(RunId runId, String profile) =>
      _inner().runStarted(runId, profile);

  @override
  Future<int> runFinished(RunId runId, String state, String? result) =>
      _inner().runFinished(runId, state, result);

  @override
  Future<int> started(RunId runId, String tool, Risk risk) =>
      _inner().started(runId, tool, risk);

  @override
  Future<int> modelStarted(RunId runId) => _inner().modelStarted(runId);

  @override
  Future<void> denied(RunId runId, String tool, Risk risk, String reason) =>
      _inner().denied(runId, tool, risk, reason);

  @override
  Future<void> finished(
    RunId runId,
    int seq,
    InvocationStatus status,
    String? error,
  ) => _inner().finished(runId, seq, status, error);

  @override
  Future<List<Invocation>> forRun(RunId runId) => _inner().forRun(runId);

  @override
  Future<List<ModelCall>> modelCallsForRun(RunId runId) =>
      _inner().modelCallsForRun(runId);

  @override
  Future<List<LifecycleRecord>> lifecycleAfter(int seq) =>
      _inner().lifecycleAfter(seq);

  @override
  Future<int> approvalRequested(
    RunId runId,
    ApprovalId id,
    String tool,
    DateTime deadline,
  ) => _inner().approvalRequested(runId, id, tool, deadline);

  @override
  Future<int> approvalResolved(
    ApprovalId id, {
    required bool granted,
    required String reason,
    DateTime? at,
  }) => _inner().approvalResolved(id, granted: granted, reason: reason, at: at);

  @override
  Future<ApprovalRecord?> approvalById(ApprovalId id) =>
      _inner().approvalById(id);

  @override
  Future<List<ApprovalRecord>> approvalsForRun(RunId runId) =>
      _inner().approvalsForRun(runId);

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) => _inner().appendTranscript(runId, message, taints: taints);

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) =>
      _inner().transcriptForRun(runId);

  @override
  Future<int> appendCompaction({
    required RunId runId,
    required int fromSeq,
    required int toSeq,
    required String summary,
    required Set<UntrustedSource> taints,
  }) => _inner().appendCompaction(
    runId: runId,
    fromSeq: fromSeq,
    toSeq: toSeq,
    summary: summary,
    taints: taints,
  );

  @override
  Future<List<CompactionRecord>> compactionsForRun(RunId runId) =>
      _inner().compactionsForRun(runId);

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) =>
      _inner().putCheckpoint(checkpoint);

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) =>
      _inner().checkpointsForRun(runId);

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) =>
      _inner().checkpointById(runId, cpId);

  @override
  Future<int> appendHostEffect(
    RunId runId,
    HostEffectOp op,
    String path,
    Risk risk, {
    String? beforeHash,
    String? afterHash,
  }) => _inner().appendHostEffect(
    runId,
    op,
    path,
    risk,
    beforeHash: beforeHash,
    afterHash: afterHash,
  );

  @override
  Future<List<HostEffectRecord>> hostEffectsForRun(RunId runId) =>
      _inner().hostEffectsForRun(runId);
}

/// A [TranscriptPort] that resolves the daemon's transcript store lazily.
///
/// The [HostApi] is built before [Daemon.start] (which registers the
/// transcript), but the transcript is only touched when a write-class host-call
/// takes a checkpoint. Resolving it on demand keeps the explicit host buildable
/// before the daemon starts.
final class _LazyTranscript implements TranscriptPort {
  TranscriptPort _inner() => getIt<TranscriptPort>();

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) => _inner().appendTranscript(runId, message, taints: taints);

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) =>
      _inner().transcriptForRun(runId);

  @override
  Future<ArtifactRef> putArtifact(List<int> content) =>
      _inner().putArtifact(content);

  @override
  Future<List<int>?> readArtifact(ArtifactRef ref) =>
      _inner().readArtifact(ref);

  @override
  Future<String> hashContent(List<int> content) =>
      _inner().hashContent(content);

  @override
  int get oversizeThresholdBytes => _inner().oversizeThresholdBytes;

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) =>
      _inner().putCheckpoint(checkpoint);

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) =>
      _inner().checkpointsForRun(runId);

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) =>
      _inner().checkpointById(runId, cpId);
}

/// Resolves the `dart` executable used to spawn the real language server, or
/// `null` when none is found (the real-server test is then soft-skipped).
String? _resolveDartOrNull() {
  final resolved = Platform.resolvedExecutable;
  if (resolved.isNotEmpty && File(resolved).existsSync() && _isDart(resolved)) {
    return resolved;
  }
  const candidates = ['/opt/dart-sdk/bin/dart', 'dart'];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// Resolves the `dart` executable, falling back to `dart`.
String _resolveDart() => _resolveDartOrNull() ?? 'dart';

bool _isDart(String path) =>
    path.endsWith('/dart') || path.endsWith(r'\dart.exe');

/// Runs [body] inside a [RunHostScope] rooted at [root] with a fail-closed
/// factory, so a built-in extension's run-scoped host resolves the root.
Future<T> _runInScope<T>(String root, Future<T> Function() body) =>
    RunHostScope.run(
      scope: RunHostScope(
        runId: RunId('run-x'),
        root: root,
        factory: _DenyFactory(),
        builtInExtensionId: 'lsp',
        builtInApproval: EffectiveApproval(
          EffectivePermissions({'host.fs:$root'}),
          const <String>{},
          const <String>{},
        ),
      ),
      body: body,
    );

/// A [HostApiFactory] that refuses every build: the fake-host tests use an
/// explicit [HostClient], so the scope's factory is never used.
final class _DenyFactory implements HostApiFactory {
  @override
  HostApi build(String extensionId, EffectiveApproval approval) =>
      throw StateError('no host factory in the fake-host test');
}

/// Releases the daemon, the client, and the temp dirs of [rig].
Future<void> _teardown(_Rig rig) async {
  rig.client.close();
  try {
    await rig.daemon.stop();
  } on Object {
    // A daemon already stopped is a no-op.
  }
  if (getIt.isRegistered<HiveJournal>()) {
    await getIt<HiveJournal>().close();
  }
  await getIt.reset();
  for (final dir in [rig.home, rig.workspace]) {
    if (dir.existsSync()) await dir.delete(recursive: true);
  }
}

/// Polls run [id] until it is finished or [_pollTimeout] elapses.
Future<RunView> _awaitFinished(AlteriOneClient client, String id) async {
  final deadline = DateTime.now().add(_pollTimeout);
  while (DateTime.now().isBefore(deadline)) {
    final view = await client.getRun(id);
    if (view.state == 'completed' || view.state == 'failed') return view;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return await client.getRun(id);
}

/// Polls the checkpoints of run [id] until at least one exists or
/// [_pollTimeout] elapses.
Future<List<CheckpointView>> _awaitCheckpoints(
  AlteriOneClient client,
  String id,
) async {
  final deadline = DateTime.now().add(_pollTimeout);
  while (DateTime.now().isBefore(deadline)) {
    final checkpoints = await client.getCheckpoints(id);
    if (checkpoints.isNotEmpty) return checkpoints;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return await client.getCheckpoints(id);
}

/// The `lsp` block the fake-host test delivers to the extension.
const Map<String, Object?> _fakeLspBlock = {
  'servers': {
    'dart': {
      'command': ['dart', 'language-server'],
      'languages': ['dart'],
      'root_markers': ['pubspec.yaml'],
      'permissions': ['process:dart'],
    },
  },
};

/// A fake host that plays one LSP server and records the order of reads and
/// writes (ported from extensions/lsp/test/apply_edit_test.dart).
final class _FakeLspHost implements HostClient {
  new({required this.respond});

  final Object? Function(Map<String, Object?> request) respond;
  final Map<String, _FakeProcess> _processes = <String, _FakeProcess>{};
  final Map<String, String> files = <String, String>{};
  final List<String> events = <String>[];
  var _seq = 0;

  _FakeProcess _state(ProcessHandle handle) =>
      _processes[handle.id] ??
      (throw StateError('unknown process ${handle.id}'));

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => _state(handle).readStdout();

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) async =>
      _state(handle).writeStdin(data);

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) async {
    final handle = ProcessHandle('fake-lsp-${_seq++}');
    _processes[handle.id] = _FakeProcess(respond);
    return handle;
  }

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) async => const ProcessRead(<int>[], true);

  @override
  Future<void> processKill(ProcessHandle handle) async {}

  @override
  Future<String> read(String path) async {
    events.add('read:$path');
    return files[path] ?? '';
  }

  @override
  Future<void> write(String path, String content) async {
    events.add('write:$path');
    files[path] = content;
  }

  @override
  Future<void> create(String path, String content) async =>
      throw UnsupportedError('create');

  @override
  Future<void> delete(String path) async => throw UnsupportedError('delete');

  @override
  Future<List<String>> list(String path) async =>
      throw UnsupportedError('list');

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      throw UnsupportedError('search');

  @override
  Future<Map<String, Object?>> shell(List<String> argv) async =>
      throw UnsupportedError('shell');

  @override
  Future<String> secret(String name) async => throw UnsupportedError('secret');

  @override
  Future<String> netGet(String uri) async => throw UnsupportedError('netGet');

  @override
  Future<String> memoryStore(Map<String, Object?> draft) async =>
      throw UnsupportedError('memoryStore');

  @override
  Future<List<Map<String, Object?>>> memoryRecall(String query) async =>
      throw UnsupportedError('memoryRecall');

  @override
  Future<Map<String, Object?>> artifactStore(List<int> data) async =>
      throw UnsupportedError('artifactStore');

  @override
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  }) async => throw UnsupportedError('netRequest');

  @override
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536}) async =>
      throw UnsupportedError('netReadBody');

  @override
  Future<void> netClose(NetHandle handle) async =>
      throw UnsupportedError('netClose');
}

final class _FakeProcess {
  new(this.respond);

  final Object? Function(Map<String, Object?> request) respond;
  final List<int> stdin = <int>[];
  final List<ProcessRead> _stdout = <ProcessRead>[];
  var _answered = 0;
  final bool _eof = false;

  void writeStdout(List<int> bytes) => _stdout.add(ProcessRead(bytes, false));

  List<Map<String, Object?>> writtenFrames() {
    final frames = <Map<String, Object?>>[];
    final buffer = stdin;
    var index = 0;
    while (true) {
      final separator = _indexOf(buffer, index, const [13, 10, 13, 10]);
      if (separator < 0) break;
      final header = ascii.decode(buffer.sublist(index, separator));
      var length = -1;
      for (final line in header.split('\r\n')) {
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        if (line.substring(0, colon).trim().toLowerCase() == 'content-length') {
          length = int.tryParse(line.substring(colon + 1).trim()) ?? -1;
        }
      }
      if (length < 0) break;
      final bodyStart = separator + 4;
      if (buffer.length < bodyStart + length) break;
      final body = buffer.sublist(bodyStart, bodyStart + length);
      index = bodyStart + length;
      final decoded = jsonDecode(utf8.decode(body));
      if (decoded is Map<String, Object?>) frames.add(decoded);
    }
    return frames;
  }

  Future<ProcessRead> readStdout() async {
    if (_stdout.isNotEmpty) return _stdout.removeAt(0);
    if (_eof) return const ProcessRead(<int>[], true);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    return const ProcessRead(<int>[], false);
  }

  void writeStdin(List<int> data) {
    stdin.addAll(data);
    final frames = writtenFrames();
    for (var i = _answered; i < frames.length; i++) {
      _answered = i + 1;
      final response = respond(frames[i]);
      if (response is Map<String, Object?>) writeStdout(_frame(response));
    }
  }
}

List<int> _frame(Map<String, Object?> message) {
  final body = utf8.encode(jsonEncode(message));
  return <int>[
    ...ascii.encode('Content-Length: ${body.length}\r\n\r\n'),
    ...body,
  ];
}

int _indexOf(List<int> haystack, int start, List<int> needle) {
  final last = haystack.length - needle.length;
  for (var i = start; i <= last; i++) {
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

Object? Function(Map<String, Object?>) _responder({
  required String method,
  required Object? result,
}) {
  return (request) {
    final m = request['method'];
    final id = request['id'];
    if (m == 'initialize') {
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'result': {'capabilities': <String, Object?>{}},
      };
    }
    if (m == 'shutdown') {
      return <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': null};
    }
    if (m == method && id != null) {
      return <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};
    }
    return null;
  };
}

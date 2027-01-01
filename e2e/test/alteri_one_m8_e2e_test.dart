// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// M8 Step 11 end-to-end MCP test (docs/plan/M8.md Step 11;
/// docs/spec/integrations-lsp-mcp.md section 28; docs/spec/testing.md
/// section 23).
///
/// A real [Daemon] runs on a temporary `ALTERIONE_HOME` with a scripted fake
/// [LlmPort] (no real model, no external network), a real [AlteriOneClient]
/// talks to it over the bound ephemeral port, and the built-in [McpExtension]
/// connects a fake stdio MCP server (a child process) through an explicit
/// [BuiltInExtensionContext] whose [HostApi] grants `process:fake` and
/// `host.secret:PATH`. The run exercises the full PolicyGate + agent loop +
/// host-call + journal stack: the model calls `mcp__fake_echo`, the tool result
/// reaches the model wrapped in untrusted markers, and a `list_changed`
/// notification adds `mcp__fake_search` to the snapshot while `mcp__fake_echo`
/// remains.
///
/// The explicit host is required: the run-scoped default
/// [BuiltInExtensionContext] grants only `host.fs` to the `workspace`
/// extension, which would deny `process.start`. Building the context with an
/// explicit [HostApiClient] over a [HostApi] that grants the MCP server's
/// permissions is the production composition for a built-in MCP extension; it
/// changes no production code or run capability.
///
/// AOT vs source: under `dart test` the host is the JIT VM; the built-in path
/// runs the extension in the daemon's own isolate, so no AOT snapshot is needed
/// here (the loaded/AOT parity is the M5 e2e's concern).
library;

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart'
    hide RunView, CheckpointView;
import 'package:alteri_one_ext_mcp/alteri_one_ext_mcp.dart';
import 'package:test/test.dart';

/// Wait-loop budget for daemon progress. `melos run test` runs four packages
/// concurrently and this file drives a fake MCP server subprocess, so a
/// few-second budget can observe a still-`queued` run on a loaded host.
const _pollTimeout = Duration(seconds: 60);

/// Framework budget for one test, above [_pollTimeout] so a poll can expire on
/// its own and report which state it expected before `package:test` kills it.
const _testTimeout = Duration(seconds: 120);

/// The input the scripted model sends to the MCP tool on the first turn.
final Map<String, Object?> _echoInput = {'message': 'hi'};

/// A [LlmPort] scripted for the MCP scenario.
///
/// The first turn requests [toolName]; the second captures the first tool
/// result the agent loop feeds back (its value and whether it succeeded) and
/// returns a final reply, so the run completes.
final class _ScriptedLlm implements LlmPort {
  new(this.toolName);

  /// The LLM tool name to request on the first turn.
  final String toolName;

  int _turns = 0;

  /// The value of the first tool result, captured on the second turn.
  Object? toolResult;

  /// The error code of the first tool result, or `null` when it succeeded.
  String? toolResultError;

  /// Whether the captured tool result was a success.
  bool get toolResultOk => _toolResultOk;
  bool _toolResultOk = false;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    _turns++;
    if (_turns == 1) {
      final call = ToolCall.valid(
        id: 'call-1',
        name: toolName,
        input: _echoInput,
      );
      return Turn('', Message.assistant('', [call]), [call]);
    }
    for (final Message message in messages) {
      for (final ToolResultBlock result in message.toolResults) {
        if (result.callId == 'call-1') {
          toolResult = result.value;
          toolResultError = result.errorCode;
          _toolResultOk = result.isOk;
        }
      }
    }
    return Turn('mcp complete', Message.assistant('mcp complete'), const []);
  }
}

/// A started daemon with the client, paths, temp dirs, and MCP extension.
final class _Rig {
  new({
    required this.daemon,
    required this.client,
    required this.paths,
    required this.home,
    required this.llm,
    required this.context,
  });

  final Daemon daemon;
  final AlteriOneClient client;
  final HomePaths paths;
  final Directory home;
  final _ScriptedLlm llm;
  final BuiltInExtensionContext context;
}

void main() {
  group('M8 Step 11 MCP e2e', () {
    test('a task run calls an MCP tool, wraps its output, and refreshes on '
        'list_changed', () async {
      final rig = await _start();
      final runId = await rig.client.createRun(
        profile: 'assistant',
        input: 'echo hi',
      );
      // The registry numbers runs from zero, so the first run of a fresh
      // daemon is `run-0`.
      expect(runId, 'run-0');

      final finished = await _awaitFinished(rig.client, runId);
      expect(finished.state, 'completed');

      // The MCP tool ran through the PolicyGate and its output reached the
      // model. MCP output is `external` risk with `untrustedOutput`, so the
      // agent loop wraps it in untrusted markers (docs/spec/domain.md
      // section 8.2); the assertion is on that wrapped text.
      expect(rig.llm.toolResultOk, isTrue, reason: 'MCP tool result failed');
      final text = rig.llm.toolResult;
      expect(text, isA<String>());
      final wrapped = text as String;
      expect(wrapped, startsWith('<<<untrusted:'));
      expect(wrapped, matches(RegExp(r'<<<end:untrusted:[0-9a-f]{32}>>>$')));
      expect(wrapped, contains('called echo'));

      // The fake server emits list_changed after ~300 ms; the snapshot must
      // gain `mcp__fake_search` while `mcp__fake_echo` remains.
      final snapshot = await _awaitTool(rig.context, 'mcp__fake_search');
      expect(snapshot, isNotNull, reason: 'list_changed did not add search');
      expect(
        rig.context.registry.snapshot('assistant').byLlmName('mcp__fake_echo'),
        isNotNull,
        reason: 'echo tool disappeared after list_changed',
      );
    }, timeout: const Timeout(_testTimeout));

    test('a denied MCP tool does not run and leaves no taint', () async {
      final rig = await _start(denyExternal: true);
      final runId = await rig.client.createRun(
        profile: 'assistant',
        input: 'echo hi',
      );
      final finished = await _awaitFinished(rig.client, runId);
      // The run still completes (the model gets an error result and replies),
      // but the tool never ran: the captured result is the `denied` error, not
      // the server's output.
      expect(finished.state, 'completed');
      expect(rig.llm.toolResultOk, isFalse, reason: 'denied tool reported ok');
      expect(rig.llm.toolResultError, 'denied');
      expect(rig.llm.toolResult, isNull);
      // A denied call adds no taint (agent_loop only taints a successful call),
      // so the run's transcript carries no `mcp__fake_*` label.
      final taints = await _runTaints(rig, runId);
      expect(
        taints.any((t) => t.toString().startsWith('mcp__fake_')),
        isFalse,
        reason: 'denied MCP tool tainted the run',
      );
    }, timeout: const Timeout(_testTimeout));
  });
}

/// Starts a daemon on a temporary `ALTERIONE_HOME` with the built-in
/// [McpExtension] wired to an explicit [HostApi] that grants the fake server's
/// `process:fake` and `host.secret:PATH`.
///
/// [denyExternal] writes a profile whose `external` risk is denied, so the MCP
/// tool (default `external` risk) is refused by the PolicyGate.
Future<_Rig> _start({bool denyExternal = false}) async {
  final home = await Directory.systemTemp.createTemp('alterione_m8_e2e_');
  final paths = HomePaths.resolve(alterioneHome: home.path);

  final configDir = Directory(paths.config)..createSync(recursive: true);
  await File('${configDir.path}/alterione.yaml').writeAsString(
    'mcp:\n'
    '  servers:\n'
    '    fake:\n'
    '      transport: stdio\n'
    '      command:\n'
    "        - '${_resolveDart()}'\n"
    "        - '${_fixturePath()}'\n"
    '        - --legacy\n'
    '      permissions:\n'
    '        - process:fake\n'
    '        - host.secret:PATH\n'
    '      env_allow:\n'
    '        - PATH\n',
  );

  final profiles = Directory('${paths.config}/profiles');
  await profiles.create(recursive: true);
  await File('${profiles.path}/assistant.yaml').writeAsString(
    'id: assistant\n'
    'model: local\n'
    'prompt: assistant\n'
    'tools: [mcp__fake_echo]\n'
    'risk_rules:\n'
    '  read: allow\n'
    '  write: allow\n'
    '  external: ${denyExternal ? 'deny' : 'allow'}\n'
    '  destructive: deny\n',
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

  final llm = _ScriptedLlm('mcp__fake_echo');

  // The explicit host: the run-scoped default grants only `host.fs` to the
  // `workspace` extension and would deny `process.start`. This [HostApi] grants
  // the fake server's `process:fake` and `host.secret:PATH` (the secret store
  // maps PATH to the parent's PATH), so the built-in MCP extension can spawn
  // the child. The `mcp` block is the daemon-injected block after
  // [Daemon.load] (M8 Step 4; Option B).
  final api = HostApi(
    permissions: EffectivePermissions({'process:fake', 'host.secret:PATH'}),
    extensionId: 'mcp',
    secrets: _PathSecrets(),
    files: DaemonHostFileSystem(home.path),
    net: const FailClosedHostNet(),
    memory: const FailClosedMemoryPort(),
    journal: _LazyJournal(),
    process: DaemonHostProcess(),
  );
  final context = BuiltInExtensionContext(
    host: HostApiClient(api),
    blocks: {'mcp': daemon.mcpBlock},
  );
  final ext = McpExtension();
  ext.register(context);
  await ext.ready;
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
    llm: llm,
    context: context,
  );
  addTearDown(() => _teardown(rig));
  return rig;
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

/// Resolves the `dart` executable used to spawn the fake MCP server.
///
/// The e2e must run under `dart test` in CI. The fallback chain keeps
/// `flutter test` working too, where [Platform.resolvedExecutable] points at
/// the Flutter test runner rather than the Dart VM.
String _resolveDart() {
  final resolved = Platform.resolvedExecutable;
  if (resolved.isNotEmpty && File(resolved).existsSync()) return resolved;
  const candidates = ['/opt/dart-sdk/bin/dart', 'dart'];
  for (final candidate in candidates) {
    if (candidate == 'dart' || File(candidate).existsSync()) return candidate;
  }
  return 'dart';
}

/// The absolute path of the fake MCP server fixture.
String _fixturePath() =>
    '${_e2ePackageRoot().path}/test/fixtures/fake_mcp_server.dart';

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
  if (rig.home.existsSync()) await rig.home.delete(recursive: true);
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

/// Polls the `assistant` snapshot until [llmName] appears or [_pollTimeout]
/// elapses.
Future<ToolSpec?> _awaitTool(
  BuiltInExtensionContext context,
  String llmName,
) async {
  final deadline = DateTime.now().add(_pollTimeout);
  while (DateTime.now().isBefore(deadline)) {
    final tool = context.registry.snapshot('assistant').byLlmName(llmName);
    if (tool != null) return tool.spec;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return context.registry.snapshot('assistant').byLlmName(llmName)?.spec;
}

/// Reads the run's transcript and returns the taint labels it carries.
Future<Set<String>> _runTaints(_Rig rig, String runId) async {
  final journal = getIt<HiveJournal>();
  final entries = await journal.transcriptForRun(RunId(runId));
  final taints = <String>{};
  for (final entry in entries) {
    for (final taint in entry.taints) {
      taints.add(taint.toString());
    }
  }
  return taints;
}

/// The `e2e` package root, found by walking up from the current directory.
Directory _e2ePackageRoot() {
  Directory dir = Directory.current;
  for (var i = 0; i < 8; i++) {
    final pubspec = File('${dir.path}/pubspec.yaml');
    if (pubspec.existsSync() &&
        pubspec.readAsStringSync().contains('name: alteri_one_e2e')) {
      return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return Directory.current.absolute;
}

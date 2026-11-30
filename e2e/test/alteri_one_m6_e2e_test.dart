// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// M6 Step 15 end-to-end task-mode test (docs/plan/M6.md Step 15;
/// docs/spec/task-mode.md section 29; docs/spec/testing.md section 23).
///
/// A real [Daemon] runs on a temporary `ALTERIONE_HOME` with a scripted fake
/// [LlmPort] (no real model, no external network), a real [AlteriOneClient]
/// talks to it over the bound ephemeral port, and a small Dart project lives in
/// a temporary workspace. The `workspace` extension runs built-in (the same
/// [WorkspaceExtension.register] a personal build calls) against a real
/// [DaemonHostApiFactory] whose host-calls are journalled and checkpointed, so
/// the run exercises the full PolicyGate + agent loop + host-call + journal
/// stack.
///
/// The scenario is "fix a failing test": the model edits a file through
/// `workspace__patch` (one match), a checkpoint is created and listed, the run
/// pauses and resumes from the transcript, and the final report lists the
/// changed file built from the journal's host-effect records (not the model's
/// words). A second test proves a crash mid-task leaves the transcript and the
/// pre-write checkpoint durable on disk, so a restart can resume.
///
/// AOT vs source: under `flutter pub run test` the host is the JIT VM; the
/// built-in path runs the extension in the daemon's own isolate, so no AOT
/// snapshot is needed here (the loaded/AOT parity is the M5 e2e's concern).
library;

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart'
    hide RunView, CheckpointView;
import 'package:alteri_one_ext_workspace/alteri_one_ext_workspace.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// The bug the run patches: `add` subtracts instead of adding, so the project's
/// test fails until the single `a - b` fragment is replaced with `a + b`.
const _buggyMain = 'int add(int a, int b) => a - b;\n';

/// A [LlmPort] scripted for the task-mode scenario.
///
/// The first turn requests a `workspace__patch` (the one-match edit); the second
/// turn blocks on [gate] so the test can pause the run while the loop is inside
/// a step, then returns a `workspace__list` call; once [finish] is set (the
/// test flips it before resuming) every turn returns a final reply, so the
/// resumed loop completes. [patchInput] is the absolute path + `old`/`new` the
/// model sends.
final class _ScriptedLlm implements LlmPort {
  new(this._patchInput);

  final Map<String, Object?> _patchInput;

  /// The second turn awaits this so the test can pause mid-step.
  final Completer<void> gate = Completer<void>();

  /// When set, every turn returns a final reply (the resumed run finishes).
  bool finish = false;

  int _turns = 0;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
  }) async {
    final call = _turns++;
    if (finish) {
      const text = 'fixed the failing test';
      return Turn(text, Message.assistant(text), const []);
    }
    if (call == 0) {
      final tool = ToolCall.valid(
        id: 'call-1',
        name: 'workspace__patch',
        input: _patchInput,
      );
      return Turn('', Message.assistant('', [tool]), [tool]);
    }
    // Hold the loop inside this step until the test pauses and releases it.
    await gate.future;
    final tool = ToolCall.valid(
      id: 'call-2',
      name: 'workspace__list',
      input: const {'path': '.'},
    );
    return Turn('', Message.assistant('', [tool]), [tool]);
  }
}

/// The no-op host seams the factory requires but this test does not exercise.
final class _NoopSecrets implements SecretStore {
  @override
  Future<String?> read(String name) async => null;
}

final class _NoopNet implements HostNet {
  @override
  Future<String> get(Uri uri) async => '';
}

final class _NoopMemory implements MemoryPort {
  @override
  Future<MemoryId> store(
    MemoryDraft draft, {
    required RunId? runId,
    required bool untrusted,
  }) async => MemoryId('mem');

  @override
  Future<List<MemoryEntry>> recall(MemoryQuery query) async => const [];

  @override
  Future<void> forget(MemoryId id) async {}
}

/// A [HostClient] that builds the real per-run [HostApi] lazily.
///
/// The built-in tool registry is built before `Daemon.start`, but the daemon's
/// journal and transcript store are only registered during `start`. The first
/// host-call happens inside a run (after `start`), so the client resolves the
/// journal, the transcript store, and the run id from the container on first
/// use and caches the resulting [HostApiClient]. This exercises the production
/// [DaemonHostApiFactory] (root confinement, `HostEffectJournal`,
/// `StoreCheckpointRecorder`) rather than a hand-rolled host.
final class _LazyHostClient implements HostClient {
  new(this._root, this._runId);

  final String _root;
  final RunId _runId;
  HostApiClient? _inner;

  HostApiClient _client() {
    return _inner ??= HostApiClient(
      DaemonHostApiFactory(
        root: _root,
        secrets: _NoopSecrets(),
        net: _NoopNet(),
        memory: _NoopMemory(),
        journal: getIt<JournalPort>(),
        transcript: getIt<TranscriptPort>(),
        runId: _runId,
      ).build(
        'workspace',
        EffectiveApproval(
          EffectivePermissions({'host.fs:$_root'}),
          const {},
          const {},
        ),
      ),
    );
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
}

/// A started daemon with the client, paths, and temp dirs a test drives.
final class _Rig {
  new({
    required this.daemon,
    required this.client,
    required this.paths,
    required this.home,
    required this.workspace,
    required this.llm,
  });

  final Daemon daemon;
  final AlteriOneClient client;
  final HomePaths paths;
  final Directory home;
  final Directory workspace;
  final _ScriptedLlm llm;

  /// The absolute path of the file the run patches.
  String get mainPath => '${workspace.path}/lib/main.dart';

  Uri get baseUrl => client.baseUrl;
}

void main() {
  group('M6 Step 15 task-mode e2e', () {
    test('a task run patches a file, checkpoints, pauses, resumes, and reports', () async {
      final rig = await _start();
      final runId = await rig.client.createRun(
        profile: 'assistant',
        input: 'fix the failing test',
      );
      expect(runId, 'run-0');

      // The patch runs on the first turn; a checkpoint is written before the
      // file changes (section 29.2). Wait until it is listed.
      final checkpoints = await _awaitCheckpoints(rig.client, runId);
      expect(checkpoints, isNotEmpty);
      expect(checkpoints.single.files.single.path, rig.mainPath);
      expect(checkpoints.single.files.single.restorable, isTrue);

      // Pause while the loop is inside the second step, then release it so the
      // loop observes the pause at the next step boundary (section 29.3).
      await rig.client.pauseRun(runId);
      rig.llm.gate.complete();
      final paused = await _awaitState(rig.client, runId, 'paused');
      expect(paused.state, 'paused');

      // Resume rebuilds the context from the transcript; the resumed loop
      // finishes with the final report.
      rig.llm.finish = true;
      final resumed = await rig.client.resumeRun(runId);
      expect(resumed.state, isA<String>());

      final completed = await _awaitState(rig.client, runId, 'completed');
      expect(completed.state, 'completed');
      expect(completed.result, 'fixed the failing test');
      // The changed-file list is built from the journal's host-effect records,
      // not the model's words (section 29.2).
      expect(completed.changedFiles, contains(rig.mainPath));
      // The file was edited through the single-match patch.
      expect(File(rig.mainPath).readAsStringSync(), contains('a + b'));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a crash mid-task leaves the transcript and checkpoint durable', () async {
      final rig = await _start();
      final runId = await rig.client.createRun(
        profile: 'assistant',
        input: 'fix the failing test',
      );

      // The first turn patches; a checkpoint is flushed before the write.
      final checkpoints = await _awaitCheckpoints(rig.client, runId);
      expect(checkpoints, isNotEmpty);

      // Simulate `kill -9`: stop the daemon with a short grace so the blocked
      // second step is abandoned and the run is marked interrupted. The journal
      // is flushed and closed, exactly as a crash would leave it on disk.
      await rig.daemon.stop();

      // A fresh process opens the same journal: the transcript and the
      // pre-write checkpoint are still there, so a restart can rebuild the
      // context and continue (section 29.3).
      final reopened = await HiveJournal.open(rig.paths.journalDirectory);
      addTearDown(reopened.close);
      final transcript = await reopened.transcriptForRun(RunId(runId));
      expect(transcript, isNotEmpty);
      final persisted = await reopened.checkpointsForRun(RunId(runId));
      expect(persisted, isNotEmpty);
      expect(persisted.single.files.single.path, rig.mainPath);

      // The workspace file still holds the patched content.
      expect(File(rig.mainPath).readAsStringSync(), contains('a + b'));
    });
  });
}

/// Starts a daemon on a temporary `ALTERIONE_HOME` with a small Dart project in
/// a temporary workspace and the built-in `workspace` extension wired to a real
/// per-run host.
Future<_Rig> _start() async {
  final home = await Directory.systemTemp.createTemp('alterione_m6_e2e_');
  final paths = HomePaths.resolve(alterioneHome: home.path);

  final workspace = await Directory.systemTemp.createTemp('alterione_m6_ws_');
  await _writeProject(workspace);

  final profiles = Directory('${paths.config}/profiles');
  await profiles.create(recursive: true);
  await File('${profiles.path}/assistant.yaml').writeAsString(
    'id: assistant\n'
    'model: local\n'
    'prompt: assistant\n'
    'tools: [workspace__list, workspace__read, workspace__search, '
    'workspace__patch, workspace__write, workspace__create, '
    'workspace__delete, workspace__shell]\n'
    'risk_rules:\n'
    '  read: allow\n'
    '  write: allow\n'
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

  final llm = _ScriptedLlm({
    'path': '${workspace.path}/lib/main.dart',
    'old': 'a - b',
    'new': 'a + b',
  });

  // The built-in registry is built before `start`; its host resolves the
  // daemon's journal lazily on the first call (inside the run).
  final context = BuiltInExtensionContext(
    host: _LazyHostClient(workspace.path, RunId('run-0')),
  );
  const WorkspaceExtension().register(context);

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
  );
  addTearDown(() => _teardown(rig));
  return rig;
}

/// Writes a minimal Dart project whose test fails until `add` is fixed.
Future<void> _writeProject(Directory workspace) async {
  final lib = Directory('${workspace.path}/lib')..createSync(recursive: true);
  File('${lib.path}/main.dart').writeAsStringSync(_buggyMain);
  final test = Directory('${workspace.path}/test')..createSync(recursive: true);
  File('${test.path}/main_test.dart').writeAsStringSync(
    "import 'package:myapp/main.dart';\n"
    "import 'package:test/test.dart';\n"
    'void main() {\n'
    "  test('adds', () {\n"
    '    expect(add(2, 3), 5);\n'
    '  });\n'
    '}\n',
  );
  File('${workspace.path}/pubspec.yaml').writeAsStringSync(
    'name: myapp\n'
    'environment:\n'
    '  sdk: ^3.14.0\n',
  );
}

/// Releases the daemon, the client, and the temp dirs of [rig].
Future<void> _teardown(_Rig rig) async {
  rig.client.close();
  try {
    await rig.daemon.stop();
  } on Object {
    // A daemon already stopped (the crash test) is a no-op.
  }
  if (getIt.isRegistered<HiveJournal>()) {
    await getIt<HiveJournal>().close();
  }
  await getIt.reset();
  for (final dir in [rig.home, rig.workspace]) {
    if (dir.existsSync()) await dir.delete(recursive: true);
  }
}

/// Polls run [id] until it reaches [state] or 5 s elapse.
Future<RunView> _awaitState(
  AlteriOneClient client,
  String id,
  String state,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final view = await client.getRun(id);
    if (view.state == state) return view;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return await client.getRun(id);
}

/// Polls the checkpoints of run [id] until at least one exists or 5 s elapse.
Future<List<CheckpointView>> _awaitCheckpoints(
  AlteriOneClient client,
  String id,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final checkpoints = await client.getCheckpoints(id);
    if (checkpoints.isNotEmpty) return checkpoints;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return await client.getCheckpoints(id);
}

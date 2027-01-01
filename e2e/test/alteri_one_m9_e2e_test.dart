// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// M9 Step 10 end-to-end triggers and approvals test (docs/plan/M9.md Step 10;
/// docs/spec/domain.md section 8.7; docs/spec/api.md section 16.3;
/// docs/spec/testing.md section 23).
///
/// A real [Daemon] runs on a temporary `ALTERIONE_HOME` with a scripted fake
/// [LlmPort] (no real model, no external network) and a real [AlteriOneClient]
/// talks to it over the bound ephemeral port. Three cases exercise the M9
/// surface end to end:
///
///  * a cron trigger whose next-fire is in the past produces exactly one run at
///    startup (missed-run collapse, section 8.7) and no duplicate on a later
///    tick;
///  * a webhook trigger with a valid HMAC-SHA256 signature starts a run (202)
///    while a bad or missing signature is rejected (401) and starts none;
///  * a run blocked in `waitingApproval` is decided through
///    `POST /v1/approvals/{id}` and resumes to completion.
///
/// A fake clock ([SchedulerBloc.useClock]) drives the follow-up tick so the
/// "no duplicate" assertion is deterministic; the missed run itself is seeded
/// by persisting a past next-fire in the trigger store before the daemon
/// starts, exactly as a daemon restarting after downtime would find it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart'
    hide RunView, CheckpointView, ApprovalRequestView;
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

/// Wait-loop budget for daemon progress. `melos run test` runs four packages
/// concurrently, so a few-second budget can observe an unfinished run or a
/// not-yet-listed trigger on a loaded host.
const _pollTimeout = Duration(seconds: 60);

/// Framework budget for one test, above [_pollTimeout] so a poll can expire on
/// its own and report which state it expected before `package:test` kills it.
const _testTimeout = Duration(seconds: 120);

/// The webhook secret the test signs with, resolved from the environment.
const String _webhookSecret = 'm9-e2e-top-secret';

/// The environment variable the webhook trigger references.
const String _webhookSecretEnv = 'ALTERIONE_M9_E2E_WEBHOOK_SECRET';

/// A [LlmPort] that returns a final reply on the first turn, so a run with no
/// tools completes immediately.
final class _FinalLlm implements LlmPort {
  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async => Turn('done', Message.assistant('done'), const []);
}

/// A [LlmPort] that requests [toolName] on the first turn and finishes on the
/// second, capturing the first tool result the agent loop feeds back.
final class _ApprovalLlm implements LlmPort {
  new(this.toolName);

  /// The LLM tool name to request on the first turn.
  final String toolName;

  int _turns = 0;

  /// The value of the first tool result, captured on the second turn.
  Object? toolResult;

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
        input: const {'q': 'x'},
      );
      return Turn('', Message.assistant('', [call]), [call]);
    }
    for (final Message message in messages) {
      for (final ToolResultBlock result in message.toolResults) {
        if (result.callId == 'call-1') toolResult = result.value;
      }
    }
    return Turn('done', Message.assistant('done'), const []);
  }
}

/// A write-risk tool that records how often it ran.
final class _WriteTool implements ToolPort {
  new(this.spec);

  @override
  final ToolSpec spec;

  /// Number of calls.
  int calls = 0;

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async {
    calls++;
    return 'saved';
  }
}

/// A [ToolRegistry] that always returns [tools].
final class _Registry implements ToolRegistry {
  new(this.tools);

  final List<ToolPort> tools;

  @override
  ToolSet snapshot(String profile) => ToolSet(tools);
}

/// An [ApprovalChannel] that never answers, so a run stays in
/// `waitingApproval` until the API decides it.
final class _NeverChannel implements ApprovalChannel {
  @override
  Future<bool> askApproval(ApprovalPrompt prompt) => Completer<bool>().future;
}

/// A started daemon with the client, paths, and temp dirs.
final class _Rig {
  new({
    required this.daemon,
    required this.client,
    required this.paths,
    required this.home,
  });

  final Daemon daemon;
  final AlteriOneClient client;
  final HomePaths paths;
  final Directory home;
}

void main() {
  group('M9 Step 10 triggers and approvals e2e', () {
    test(
      'a cron trigger missed while down fires exactly one run at startup',
      () async {
        final rig = await _start(
          triggers: {
            'daily.yaml':
                'triggers:\n'
                '  - id: daily\n'
                '    profile: assistant\n'
                '    cron: "0 9 * * *"\n',
          },
          llm: _FinalLlm(),
          // Seed a next-fire far in the past, as a daemon restarting after
          // downtime would find it persisted (section 8.7).
          seedStore: (paths) async {
            final store = await HiveTriggerStore.open(paths.journalDirectory);
            await store.write('daily', nextFire: DateTime(2020, 1, 1, 9));
            await store.close();
          },
        );

        // The startup missed-run collapse creates exactly one run.
        final runs = await _awaitRuns(rig.client, 1);
        expect(runs, hasLength(1));
        final finished = await _awaitFinished(rig.client, runs.single.id);
        expect(finished.state, 'completed');

        // A subsequent tick at a fixed clock before the next 09:00 fires no
        // duplicate: the missed slot was advanced past, not replayed.
        final scheduler = getIt<SchedulerBloc>();
        scheduler.useClock(() => DateTime(2026, 3, 10, 10, 15));
        scheduler.add(SchedulerTickEvent(DateTime(2026, 3, 10, 10, 15)));
        await Future<void>.delayed(const Duration(milliseconds: 100));

        final after = await rig.client.listRuns();
        expect(after, hasLength(1), reason: 'a duplicate run was created');
      },
      timeout: const Timeout(_testTimeout),
    );

    test(
      'a webhook trigger accepts a valid HMAC and rejects a bad one',
      () async {
        final rig = await _start(
          triggers: {
            'hook.yaml':
                'triggers:\n'
                '  - id: hook\n'
                '    profile: assistant\n'
                '    webhook:\n'
                '      secret: \${env:$_webhookSecretEnv}\n',
          },
          environment: {_webhookSecretEnv: _webhookSecret},
          llm: _FinalLlm(),
        );

        final uri = Uri.parse(
          'http://127.0.0.1:${rig.daemon.port}/v1/triggers/hook/webhook',
        );
        final body = utf8.encode('{"event":"ping"}');

        // A missing signature is a 401 and starts no run.
        final missing = await http.post(uri, body: body);
        expect(missing.statusCode, 401);
        expect(await rig.client.listRuns(), isEmpty);

        // A bad signature is a 401 and starts no run.
        final bad = await http.post(
          uri,
          headers: {'x-alterione-signature': 'sha256=deadbeef'},
          body: body,
        );
        expect(bad.statusCode, 401);
        expect(await rig.client.listRuns(), isEmpty);

        // A valid HMAC-SHA256 signature over the raw body is a 202 and a run.
        final signature = Hmac(
          sha256,
          utf8.encode(_webhookSecret),
        ).convert(body).toString();
        final valid = await http.post(
          uri,
          headers: {'x-alterione-signature': 'sha256=$signature'},
          body: body,
        );
        expect(valid.statusCode, 202);

        final runs = await _awaitRuns(rig.client, 1);
        expect(runs, hasLength(1));
        final finished = await _awaitFinished(rig.client, runs.single.id);
        expect(finished.state, 'completed');
      },
      timeout: const Timeout(_testTimeout),
    );

    test('an approval decided through the API resumes a blocked run', () async {
      final tool = _WriteTool(
        ToolSpec.defaults(
          name: 'save',
          llmName: 'ext__save',
          description: 'save a value',
          risk: Risk.write,
        ),
      );
      final llm = _ApprovalLlm('ext__save');
      final rig = await _start(
        profileTools: const ['ext__save'],
        writeRisk: 'ask',
        llm: llm,
        approvalChannel: _NeverChannel(),
        toolRegistry: _Registry([tool]),
      );

      final runId = await rig.client.createRun(
        profile: 'assistant',
        input: 'save something',
      );
      expect(runId, 'run-0');

      // The run blocks in `waitingApproval`; wait for the request to surface.
      final approval = await _awaitApproval(rig.client);
      expect(approval.runId, runId);
      expect(approval.tool, 'ext__save');

      // Decide it through the API; the run resumes and the tool runs once.
      final decision = await rig.client.decideApproval(approval.id, true);
      expect(decision.approved, isTrue);

      final finished = await _awaitFinished(rig.client, runId);
      expect(finished.state, 'completed');
      expect(
        tool.calls,
        1,
        reason: 'the approved tool did not run exactly once',
      );
      expect(llm.toolResult, isNotNull);
    }, timeout: const Timeout(_testTimeout));
  });
}

/// Starts a daemon on a temporary `ALTERIONE_HOME` with the given triggers,
/// profile, and (optionally) an approval channel and tool registry.
///
/// [seedStore], when given, runs before the daemon starts so a test can persist
/// a trigger record (for example a past next-fire) the scheduler reads at
/// startup.
Future<_Rig> _start({
  Map<String, String> triggers = const {},
  Map<String, String> environment = const {},
  List<String> profileTools = const [],
  String writeRisk = 'allow',
  required LlmPort llm,
  ApprovalChannel? approvalChannel,
  ToolRegistry? toolRegistry,
  Future<void> Function(HomePaths paths)? seedStore,
}) async {
  final home = await Directory.systemTemp.createTemp('alterione_m9_e2e_');
  final paths = HomePaths.resolve(alterioneHome: home.path);

  final configDir = Directory(paths.config)..createSync(recursive: true);
  final profiles = Directory('${configDir.path}/profiles');
  await profiles.create(recursive: true);
  await File('${profiles.path}/assistant.yaml').writeAsString(
    'id: assistant\n'
    'model: local\n'
    'prompt: assistant\n'
    'tools: [${profileTools.join(', ')}]\n'
    'risk_rules:\n'
    '  read: allow\n'
    '  write: $writeRisk\n'
    '  external: allow\n'
    '  destructive: deny\n',
  );

  if (triggers.isNotEmpty) {
    final triggersDir = Directory('${paths.config}/triggers');
    await triggersDir.create(recursive: true);
    for (final MapEntry<String, String> file in triggers.entries) {
      await File('${triggersDir.path}/${file.key}').writeAsString(file.value);
    }
  }

  if (seedStore != null) await seedStore(paths);

  final daemon = await Daemon.load(
    paths: paths,
    environment: environment,
    shutdownTimeout: const Duration(milliseconds: 200),
    serverInfo: ServerInfo(
      protocolVersion: 1,
      sdk: '3.14.0',
      capabilities: const ['sse'],
    ),
  );

  await daemon.start(
    llm: llm,
    approvalChannel: approvalChannel,
    toolRegistry: toolRegistry,
  );

  final token = TokenStore(paths.config).loadOrCreate();
  final client = AlteriOneClient(
    baseUrl: Uri.parse('http://127.0.0.1:${daemon.port}'),
    token: token,
  );

  final rig = _Rig(daemon: daemon, client: client, paths: paths, home: home);
  addTearDown(() => _teardown(rig));
  return rig;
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
  if (rig.home.existsSync()) await rig.home.delete(recursive: true);
}

/// Polls the run list until it holds [count] runs or [_pollTimeout] elapses.
Future<List<RunView>> _awaitRuns(AlteriOneClient client, int count) async {
  final deadline = DateTime.now().add(_pollTimeout);
  while (DateTime.now().isBefore(deadline)) {
    final runs = await client.listRuns();
    if (runs.length >= count) return runs;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return await client.listRuns();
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

/// Polls the pending approvals until one appears or [_pollTimeout] elapses.
Future<ApprovalRequestView> _awaitApproval(AlteriOneClient client) async {
  final deadline = DateTime.now().add(_pollTimeout);
  while (DateTime.now().isBefore(deadline)) {
    final approvals = await client.listApprovals();
    if (approvals.isNotEmpty) return approvals.first;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw StateError('no pending approval appeared');
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Signed-extension end-to-end test (issue #220; docs/spec/extensions.md
/// section 11.4; docs/security/signing.md; docs/spec/api.md section 16.3).
///
/// Four cases drive a real [Daemon] over a temporary `ALTERIONE_HOME` with the
/// real `ExtensionInstaller`, the real `SignedManifestVerifier`, the real
/// `IsolateExtensionTransport`, and the API approval channel
/// (`ApiApprovalChannel` over `POST /v1/approvals/{id}`). The daemon runs with a
/// scripted fake [LlmPort], so no model and no external network are involved.
///
/// A JIT test host can only `Isolate.spawnUri` a source module; it cannot load
/// an AOT snapshot. The fixture module is therefore a `.dart` file under
/// `<data>/extensions` that calls the real `runExtension`; AOT loading remains
/// the slow, manual smoke test run by `alterione build` (ADR-0007).
///
/// The temporary home is created under the `e2e` package, so the fixture's
/// `package:` imports resolve through the workspace `package_config.json`.
///
/// Cases:
///  1. a trusted module loads and its tool runs after the owner approves the
///     pending request through `POST /v1/approvals/{id}`;
///  2. a module signed by a key absent from `trust.yaml` is rejected;
///  3. a module edited after signing is rejected by the `sha256` check;
///  4. a module whose trusted key is past `not_after` is rejected as revoked.
///
/// The API exposes a rejected module through `GET /v1/doctor`: the
/// `extension_signatures` check reports the module id and its reason as `warn`,
/// so the operator sees why a module they expected is missing. Cases 2–4 also
/// assert that the daemon still starts, the extension never reaches `loaded`,
/// and its tool answers `tool_unavailable`; the rejection reason is covered
/// directly by the `SignedManifestVerifier` and `ExtensionInstaller` unit
/// tests.
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart'
    hide RunView, CheckpointView, ApprovalRequestView, ExtensionView;
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

/// Wait-loop budget for daemon progress. `melos run test` runs several packages
/// concurrently, so a few-second budget can observe an unfinished run on a
/// loaded host.
const _pollTimeout = Duration(seconds: 60);

/// Framework budget for one test, above [_pollTimeout] so a poll can expire on
/// its own before `package:test` kills it.
const _testTimeout = Duration(seconds: 120);

/// The input the fake model passes to the fixture tool. A mutable map keeps the
/// payload sendable across the isolate boundary without the JIT's const-map
/// edge case.
final _toolInput = <String, Object?>{'city': 'Paris', 'days': 3};

/// The fixture module: a source file the JIT host can `Isolate.spawnUri`. It
/// calls the real `runExtension`, so the loaded path exercises the real SDK
/// runtime, not a test double.
const _moduleSource = r'''
import 'dart:isolate';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';

void main(List<String> args, SendPort host) {
  runExtension(host, (ext) {
    ext.tool(
      ToolSpec.defaults(
        name: 'forecast',
        llmName: 'weather__forecast',
        description: 'Weather forecast for a city.',
        risk: Risk.external,
        inputSchema: {
          'type': 'object',
          'properties': {
            'city': {'type': 'string'},
            'days': {'type': 'integer'},
          },
          'required': ['city'],
        },
      ),
      (input) async => {
        'city': input['city'],
        'days': input['days'],
        'summary': 'clear, 21 °C',
      },
    );
  });
}
''';

/// A [LlmPort] that requests [toolName] on the first turn and finishes on the
/// second, capturing the tool result the agent loop feeds back.
final class _ScriptedLlm implements LlmPort {
  new(this.toolName);

  /// The LLM tool name to request on the first turn.
  final String toolName;

  int _turns = 0;

  /// The value of the first tool result, captured on the second turn.
  Object? toolResult;

  /// Whether the first tool result was a success.
  bool toolResultOk = false;

  /// The machine-readable error of the first tool result, if it failed.
  String? toolResultError;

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
        input: _toolInput,
      );
      return Turn('', Message.assistant('', [call]), [call]);
    }
    for (final message in messages) {
      for (final result in message.toolResults) {
        if (result.callId == 'call-1') {
          toolResult = result.value;
          toolResultOk = result.isOk;
          toolResultError = result.errorCode;
        }
      }
    }
    return Turn('done', Message.assistant('done'), const []);
  }
}

/// A resolved temporary home and its directories.
final class _Home {
  new({required this.root, required this.paths});

  final Directory root;
  final HomePaths paths;

  Directory get dataExtensions => Directory('${paths.data}/extensions');
}

/// A started daemon with the client and the owner token.
final class _Rig {
  new({required this.daemon, required this.client, required this.token});

  final Daemon daemon;
  final AlteriOneClient client;
  final String token;

  String get baseUrl => 'http://127.0.0.1:${daemon.port}';
}

void main() {
  group('signed extension loading e2e', () {
    test(
      'a trusted module loads and its tool runs after API approval',
      () async {
        final home = await _createHome();
        final signer = ExtensionSigner();
        final pair = await signer.generateKeyPair();
        _writeTrust(home, publicKey: pair.publicKey);
        await _writeSignedModule(
          home,
          signer: signer,
          privateKey: pair.privateKey,
          keyId: 'owner-2026',
        );
        _writeProfile(home);
        _writeApproval(home);

        final llm = _ScriptedLlm('weather__forecast');
        final rig = await _start(home, llm: llm);

        await _awaitLoaded(rig.client, 'weather');

        final runId = await rig.client.createRun(
          profile: 'assistant',
          input: 'weather in Paris for 3 days',
        );
        final approval = await _awaitApproval(rig.client);
        expect(approval.runId, runId);
        expect(approval.tool, 'weather__forecast');

        final decision = await rig.client.decideApproval(approval.id, true);
        expect(decision.approved, isTrue);

        final finished = await _awaitFinished(rig.client, runId);
        expect(finished.state, 'completed');

        final failures = (await getIt<JournalPort>().forRun(RunId(runId)))
            .where((invocation) => invocation.status == InvocationStatus.failed)
            .map((invocation) => invocation.error)
            .toList();

        // The tool ran through the real transport and its output reached the
        // model. A loaded tool is `external` risk with untrusted output, so the
        // agent loop wraps it (docs/spec/domain.md section 8.2).
        expect(
          llm.toolResultOk,
          isTrue,
          reason:
              'tool result failed: error=${llm.toolResultError} '
              'value=${llm.toolResult} journal=$failures',
        );
        final text = llm.toolResult;
        expect(text, isA<String>());
        expect(text as String, contains('clear, 21 °C'));

        // The same result is recorded in the run's transcript.
        final results = _toolResults(await _fetchTranscript(rig, runId));
        expect(
          results.any(
            (result) => '${result['value']}'.contains('clear, 21 °C'),
          ),
          isTrue,
          reason: 'the tool result did not reach the transcript',
        );

        final doctor = await rig.client.getDoctorReport();
        final signatures = doctor.checks.firstWhere(
          (check) => check.name == 'extension_signatures',
        );
        expect(signatures.status, 'ok');
        expect(signatures.detail, contains('weather: ok'));
      },
      timeout: const Timeout(_testTimeout),
    );

    test('a module signed by an unknown key is rejected', () async {
      final home = await _createHome();
      final signer = ExtensionSigner();
      final trusted = await signer.generateKeyPair();
      final unknown = await signer.generateKeyPair();
      _writeTrust(home, publicKey: trusted.publicKey);
      await _writeSignedModule(
        home,
        signer: signer,
        privateKey: unknown.privateKey,
        keyId: 'other-2026',
      );
      _writeProfile(home);
      _writeApproval(home);

      final llm = _ScriptedLlm('weather__forecast');
      final rig = await _start(home, llm: llm);
      await _expectRejected(rig, llm, reason: 'unknownKey');
    }, timeout: const Timeout(_testTimeout));

    test('a module edited after signing is rejected', () async {
      final home = await _createHome();
      final signer = ExtensionSigner();
      final pair = await signer.generateKeyPair();
      _writeTrust(home, publicKey: pair.publicKey);
      final module = await _writeSignedModule(
        home,
        signer: signer,
        privateKey: pair.privateKey,
        keyId: 'owner-2026',
      );
      // Same sidecar and signature, different module bytes: the sha256 check
      // must run before the module is ever spawned.
      module.writeAsStringSync('$_moduleSource\n// edited after signing\n');
      _writeProfile(home);
      _writeApproval(home);

      final llm = _ScriptedLlm('weather__forecast');
      final rig = await _start(home, llm: llm);
      await _expectRejected(rig, llm, reason: 'hashMismatch');
    }, timeout: const Timeout(_testTimeout));

    test('a module signed by an expired key is rejected as revoked', () async {
      final home = await _createHome();
      final signer = ExtensionSigner();
      final pair = await signer.generateKeyPair();
      _writeTrust(
        home,
        publicKey: pair.publicKey,
        notAfter: '2020-01-01T00:00:00Z',
      );
      await _writeSignedModule(
        home,
        signer: signer,
        privateKey: pair.privateKey,
        keyId: 'owner-2026',
      );
      _writeProfile(home);
      _writeApproval(home);

      final llm = _ScriptedLlm('weather__forecast');
      final rig = await _start(home, llm: llm);
      await _expectRejected(rig, llm, reason: 'revokedKey');
    }, timeout: const Timeout(_testTimeout));
  });
}

/// Creates a temporary home under the `e2e` package and its config/data dirs.
///
/// The home lives inside the package tree so a spawned fixture module resolves
/// its `package:` imports through the workspace `package_config.json`; a temp
/// dir outside the tree would not.
Future<_Home> _createHome() async {
  final root = await Directory(_e2ePackageRoot().path).createTemp('.tmp_home_');
  final paths = HomePaths.resolve(alterioneHome: root.path);
  Directory(paths.config).createSync(recursive: true);
  Directory('${paths.config}/profiles').createSync(recursive: true);
  Directory('${paths.data}/extensions').createSync(recursive: true);
  addTearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });
  return _Home(root: root, paths: paths);
}

/// Starts a daemon over [home] with the API approval channel (no explicit
/// `approvalChannel`) and a client for its owner token.
Future<_Rig> _start(_Home home, {required LlmPort llm}) async {
  final daemon = await Daemon.load(
    paths: home.paths,
    environment: <String, String>{'ALTERIONE_HOME': home.root.path},
    shutdownTimeout: const Duration(milliseconds: 200),
    serverInfo: ServerInfo(
      protocolVersion: 1,
      sdk: '3.14.0',
      capabilities: const <String>['sse'],
    ),
  );
  await daemon.start(llm: llm);
  final token = TokenStore(home.paths.config).loadOrCreate();
  final client = AlteriOneClient(
    baseUrl: Uri.parse('http://127.0.0.1:${daemon.port}'),
    token: token,
  );
  final rig = _Rig(daemon: daemon, client: client, token: token);
  addTearDown(() => _teardown(rig));
  return rig;
}

/// Releases the daemon, the client, and the container of [rig].
Future<void> _teardown(_Rig rig) async {
  rig.client.close();
  try {
    await rig.daemon.stop();
  } on Object {
    // A daemon that failed mid-start may already be stopped.
  }
  if (getIt.isRegistered<HiveJournal>()) {
    await getIt<HiveJournal>().close();
  }
  await getIt.reset();
}

/// Writes a profile that exposes the loaded tool and asks the owner for the
/// `external` risk a loaded extension declares.
void _writeProfile(_Home home) {
  File('${home.paths.config}/profiles/assistant.yaml').writeAsStringSync(
    'id: assistant\n'
    'model: local\n'
    'prompt: assistant\n'
    'tools: [weather__forecast]\n'
    'risk_rules:\n'
    '  external: ask\n',
  );
}

/// Writes the owner approval `<config>/extensions/weather.yaml`.
void _writeApproval(_Home home) {
  final dir = Directory('${home.paths.config}/extensions')
    ..createSync(recursive: true);
  File('${dir.path}/weather.yaml').writeAsStringSync(
    'permissions: []\n'
    'observes: []\n'
    'skills: []\n',
  );
}

/// Writes the trust anchor with one Ed25519 key.
void _writeTrust(
  _Home home, {
  String keyId = 'owner-2026',
  required String publicKey,
  String? notAfter,
}) {
  final buffer = StringBuffer()
    ..writeln('keys:')
    ..writeln('  - key_id: $keyId')
    ..writeln('    public_key: $publicKey');
  if (notAfter != null) buffer.writeln('    not_after: $notAfter');
  File('${home.paths.config}/trust.yaml').writeAsStringSync('$buffer');
}

/// Writes the fixture module and its signed sidecar.
///
/// The signature is over `canonicalJson` of the manifest with `signature`
/// excluded, exactly as `ExtensionSigner` and the core verifier compute it.
Future<File> _writeSignedModule(
  _Home home, {
  required ExtensionSigner signer,
  required String privateKey,
  required String keyId,
  String source = _moduleSource,
}) async {
  final module = File('${home.dataExtensions.path}/weather_module.dart')
    ..writeAsStringSync(source);
  final manifest = _manifestJson(
    sha256: sha256Hex(module.readAsBytesSync()),
    keyId: keyId,
  );
  manifest['signature'] = await signer.sign(manifest, privateKey: privateKey);
  File('${module.path}.json').writeAsStringSync(jsonEncode(manifest));
  return module;
}

/// The sidecar manifest for the fixture module.
Map<String, Object?> _manifestJson({
  required String sha256,
  required String keyId,
}) => <String, Object?>{
  'id': 'weather',
  'version': '1.0.0',
  'contract': '0.8.0',
  'sdk': '3.14.0',
  'target': 'linux-x64',
  'provides': <String, Object?>{
    'tools': <String>['forecast'],
    'triggers': <String>[],
    'channels': <String>[],
    'context': <String>[],
    'memory_backend': false,
    'skills': <String>[],
  },
  'permissions': <String>[],
  'observes': <String>[],
  'sha256': sha256,
  'key_id': keyId,
};

/// Asserts a fixture module was rejected while the daemon kept serving.
///
/// The rejected module never enters the extension registry, so the run that
/// asks for its tool gets `tool_unavailable`, proving it was never callable.
/// `GET /v1/doctor` names the module under `extension_signatures` with the
/// verifier's reason, so the owner can tell an unknown key from a tampered
/// module or a revoked key.
Future<void> _expectRejected(
  _Rig rig,
  _ScriptedLlm llm, {
  required String reason,
}) async {
  expect(
    await rig.client.health(),
    'ok',
    reason: 'a rejected module must not stop the daemon',
  );

  final extensions = await rig.client.listExtensions();
  expect(
    extensions.where((extension) => extension.id == 'weather'),
    isEmpty,
    reason: 'a rejected module must not reach the registry',
  );

  final runId = await rig.client.createRun(
    profile: 'assistant',
    input: 'weather in Paris for 3 days',
  );
  final finished = await _awaitFinished(rig.client, runId);
  expect(finished.state, 'completed');
  expect(llm.toolResultOk, isFalse);
  expect(llm.toolResultError, 'tool_unavailable');

  final results = _toolResults(await _fetchTranscript(rig, runId));
  expect(results, isNotEmpty);
  expect(
    results.any((result) => result['error'] == 'tool_unavailable'),
    isTrue,
    reason: 'an unloaded tool must not be callable',
  );

  final doctor = await rig.client.getDoctorReport();
  final signatures = doctor.checks.firstWhere(
    (check) => check.name == 'extension_signatures',
  );
  expect(signatures.status, 'warn');
  expect(
    signatures.detail,
    contains('weather: rejected'),
    reason: signatures.detail,
  );
  expect(signatures.detail, contains(reason), reason: signatures.detail);
}

/// Polls `GET /v1/extensions` until [id] is `loaded` or [_pollTimeout] elapses.
Future<void> _awaitLoaded(AlteriOneClient client, String id) async {
  final deadline = DateTime.now().add(_pollTimeout);
  var last = <ExtensionView>[];
  while (DateTime.now().isBefore(deadline)) {
    last = await client.listExtensions();
    for (final extension in last) {
      if (extension.id == id && extension.state == 'loaded') return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw StateError('extension "$id" did not reach loaded: $last');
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

/// Reads `GET /v1/runs/{id}/transcript` with the owner token.
Future<Map<String, Object?>> _fetchTranscript(_Rig rig, String runId) async {
  final response = await http.get(
    Uri.parse('${rig.baseUrl}/v1/runs/$runId/transcript'),
    headers: <String, String>{'authorization': 'Bearer ${rig.token}'},
  );
  expect(response.statusCode, 200, reason: response.body);
  final decoded = jsonDecode(response.body);
  if (decoded is! Map<String, Object?>) {
    throw const FormatException('transcript is not a JSON object');
  }
  return decoded;
}

/// The `tool_results` objects of every transcript entry.
List<Map<String, Object?>> _toolResults(Map<String, Object?> transcript) {
  final entries = transcript['entries'];
  if (entries is! List) return const <Map<String, Object?>>[];
  final results = <Map<String, Object?>>[];
  for (final entry in entries) {
    if (entry is! Map<String, Object?>) continue;
    final toolResults = entry['tool_results'];
    if (toolResults is! List) continue;
    for (final result in toolResults) {
      if (result is Map<String, Object?>) results.add(result);
    }
  }
  return results;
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

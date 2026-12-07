// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Build → install → load end-to-end test (issue #222;
/// docs/spec/extensions.md section 11.7; ADR-0007, ADR-0046).
///
/// The test runs the real chain on a temporary `ALTERIONE_HOME` and build root:
/// `runBuild` compiles the `runtime-weather` distribution (bundle and signed
/// AOT module), `--install` copies the verified pair into `<data>/extensions`,
/// and a host process then hosts it. The host is compiled with `dart compile
/// exe` and run as a subprocess because the JIT test host (`dart test`) cannot
/// `Isolate.spawnUri` an AOT snapshot; the module is the one the build
/// generated, not a hand-written fixture, so the generated module, the generated
/// sidecar, and the built bundle are all exercised.
///
/// The host fixture deliberately does not use the compiled `alterione` binary:
/// that entry point requires a real LLM provider. It starts the real `Daemon`
/// with a scripted fake `LlmPort` instead; no model and no external network are
/// involved. `Daemon.start` loads every verified pair already in
/// `<data>/extensions`, so the first `loaded` state is the install → load link;
/// the test then calls the tool, unloads, and reloads through the HTTP routes.
///
/// Building and compiling three artefacts is slow, so the test is gated behind
/// `ALTERIONE_AOT_LOAD=1` and the default `melos run test` skips it with the
/// reason below. The temporary directories are deleted in teardown.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_bin/src/build/build_command.dart';
import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_core/alteri_one_core.dart'
    show HomePaths, TokenStore;
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

/// Poll and process budget for the daemon progress after the slow build.
const _pollTimeout = Duration(seconds: 60);

/// Framework budget for one test, above [_pollTimeout] and the compiles.
const _testTimeout = Duration(minutes: 20);

/// Whether the gated AOT load test runs.
bool aotLoadEnabled() => Platform.environment['ALTERIONE_AOT_LOAD'] == '1';

void main() {
  test(
    'builds, installs and loads a generated signed module over HTTP',
    () async {
      final String e2eRoot = _e2ePackageRoot().path;
      final String repoRoot = _repoRoot();
      final Directory home = await Directory.systemTemp.createTemp(
        'alterione_aot_home_',
      );
      final Directory work = await Directory.systemTemp.createTemp(
        'alterione_aot_build_',
      );
      addTearDown(() async {
        if (home.existsSync()) await home.delete(recursive: true);
        if (work.existsSync()) await work.delete(recursive: true);
      });

      final HomePaths paths = HomePaths.resolve(alterioneHome: home.path);
      final Directory configDir = Directory(paths.config)
        ..createSync(recursive: true);
      Directory('${paths.config}/profiles').createSync(recursive: true);

      const keyId = 'owner-2026';
      final signer = ExtensionSigner();
      final pair = await signer.generateKeyPair();
      _writeTrust(configDir, publicKey: pair.publicKey, keyId: keyId);
      File('${configDir.path}/signing.key').writeAsStringSync(pair.privateKey);
      _writeApproval(configDir);
      _writeProfile(configDir);
      // Pre-create the owner token so the client does not race the host's own
      // `TokenStore.loadOrCreate()`; the host reuses the file unchanged.
      final String token = TokenStore(paths.config).loadOrCreate();

      // `runBuild` reads the distribution from its root and resolves the
      // workspace packages from the repository, so the output stays in the
      // temporary root while the scan sees the real packages.
      _copyDir(
        Directory('$repoRoot/distributions/runtime-weather'),
        Directory('${work.path}/distributions/runtime-weather'),
      );
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runBuild(
        <String>[
          'distributions/runtime-weather',
          '--key-id',
          keyId,
          '--install',
        ],
        root: work.path,
        workspaceRoot: repoRoot,
        environment: <String, String>{
          ...Platform.environment,
          'ALTERIONE_HOME': home.path,
        },
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());

      final buildDir = '${work.path}/build/distributions/runtime-weather';
      expect(
        File('$buildDir/build/bundle/bin/main').existsSync(),
        isTrue,
        reason: 'the build did not produce the bundle:\n$out',
      );
      expect(File('$buildDir/extensions/weather.aot').existsSync(), isTrue);
      expect(
        File('$buildDir/extensions/weather.aot.json').existsSync(),
        isTrue,
      );
      final installed = '${paths.data}/extensions';
      expect(
        File('$installed/weather.aot').existsSync(),
        isTrue,
        reason: '--install did not copy the module:\n$out',
      );
      expect(File('$installed/weather.aot.json').existsSync(), isTrue);

      final String hostPath = '${work.path}/aot_host';
      await _dart(<String>[
        'compile',
        'exe',
        'test/fixtures/aot_host.dart',
        '-o',
        hostPath,
      ], e2eRoot);

      final Process host = await Process.start(
        hostPath,
        const <String>[],
        environment: <String, String>{'ALTERIONE_HOME': home.path},
      );
      addTearDown(() {
        host.kill(ProcessSignal.sigkill);
      });
      final stderrBuffer = StringBuffer();
      host.stderr.transform(utf8.decoder).listen(stderrBuffer.write);
      final serving = Completer<int>();
      host.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            final match = RegExp(r'serving on (\d+)').firstMatch(line);
            if (match != null && !serving.isCompleted) {
              serving.complete(int.parse(match.group(1)!));
            }
          });
      final exitCodeFuture = host.exitCode;
      unawaited(
        exitCodeFuture.then((code) {
          if (!serving.isCompleted) {
            serving.completeError(
              StateError(
                'host exited with $code before serving:\n$stderrBuffer',
              ),
            );
          }
        }),
      );
      final int port = await serving.future.timeout(
        const Duration(seconds: 120),
        onTimeout: () {
          throw StateError('host did not print serving:\n$stderrBuffer');
        },
      );
      final baseUrl = 'http://127.0.0.1:$port';
      final client = AlteriOneClient(baseUrl: Uri.parse(baseUrl), token: token);
      addTearDown(client.close);

      // The startup scan of `<data>/extensions` is the install → load link.
      await _awaitState(client, 'weather', 'loaded');

      final String runId = await client.createRun(
        profile: 'assistant',
        input: 'weather in Paris for 3 days',
      );
      final approval = await _awaitApproval(client);
      expect(approval.runId, runId);
      expect(approval.tool, 'weather__forecast');
      final decision = await client.decideApproval(approval.id, true);
      expect(decision.approved, isTrue);

      final finished = await _awaitFinished(client, runId);
      expect(finished.state, 'completed');
      final results = _toolResults(
        await _fetchTranscript(baseUrl, token, runId),
      );
      expect(
        results.any((result) => '${result['value']}'.contains('clear, 21 °C')),
        isTrue,
        reason:
            'the generated AOT module tool did not run; transcript tool '
            'results: $results, daemon stderr:\n$stderrBuffer',
      );

      await _extensionAction(baseUrl, token, 'weather', 'unload');
      await _awaitState(client, 'weather', 'stopped');

      // Explicit reload through `POST /v1/extensions/weather:load`.
      await _extensionAction(baseUrl, token, 'weather', 'load');
      await _awaitState(client, 'weather', 'loaded');

      host.kill();
      final int exitCode = await exitCodeFuture.timeout(
        const Duration(seconds: 30),
        onTimeout: () => throw StateError(
          'host did not exit after SIGTERM; stderr:\n$stderrBuffer',
        ),
      );
      expect(exitCode, 0, reason: stderrBuffer.toString());
    },
    skip: aotLoadEnabled()
        ? false
        : 'set ALTERIONE_AOT_LOAD=1: builds a bundle and module and compiles '
              'a host',
    timeout: const Timeout(_testTimeout),
  );
}

/// Runs `dart [args]` in [cwd] and throws with the stderr on a non-zero exit.
Future<void> _dart(List<String> args, String cwd) async {
  final ProcessResult result = await Process.run(
    'dart',
    args,
    workingDirectory: cwd,
  );
  if (result.exitCode != 0) {
    throw StateError(
      'dart ${args.join(' ')} failed (exit ${result.exitCode}):\n'
      '${result.stderr}',
    );
  }
}

/// Writes the trust anchor with one Ed25519 key.
void _writeTrust(
  Directory configDir, {
  required String publicKey,
  required String keyId,
}) {
  File('${configDir.path}/trust.yaml').writeAsStringSync(
    'keys:\n  - key_id: $keyId\n    public_key: $publicKey\n',
  );
}

/// Writes the owner approval `<config>/extensions/weather.yaml`.
void _writeApproval(Directory configDir) {
  final Directory dir = Directory('${configDir.path}/extensions')
    ..createSync(recursive: true);
  File('${dir.path}/weather.yaml').writeAsStringSync(
    'permissions: []\n'
    'observes: []\n'
    'skills: []\n',
  );
}

/// Writes the profile that exposes the tool and asks for its `external` risk.
void _writeProfile(Directory configDir) {
  File('${configDir.path}/profiles/assistant.yaml').writeAsStringSync(
    'id: assistant\n'
    'model: local\n'
    'prompt: assistant\n'
    'tools: [weather__forecast]\n'
    'risk_rules:\n'
    '  external: ask\n',
  );
}

/// Sends `POST /v1/extensions/<id>:<action>` and expects a 200.
Future<void> _extensionAction(
  String baseUrl,
  String token,
  String id,
  String action,
) async {
  final response = await http.post(
    Uri.parse('$baseUrl/v1/extensions/$id:$action'),
    headers: <String, String>{'authorization': 'Bearer $token'},
  );
  expect(response.statusCode, 200, reason: response.body);
}

/// Polls `GET /v1/extensions` until [id] reports [state] or the budget ends.
Future<void> _awaitState(
  AlteriOneClient client,
  String id,
  String state,
) async {
  final deadline = DateTime.now().add(_pollTimeout);
  var last = <ExtensionView>[];
  while (DateTime.now().isBefore(deadline)) {
    last = await client.listExtensions();
    for (final view in last) {
      if (view.id == id && view.state == state) return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw StateError('extension "$id" did not reach $state: $last');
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
Future<Map<String, Object?>> _fetchTranscript(
  String baseUrl,
  String token,
  String runId,
) async {
  final response = await http.get(
    Uri.parse('$baseUrl/v1/runs/$runId/transcript'),
    headers: <String, String>{'authorization': 'Bearer $token'},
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

/// The repository root, found by walking up from the `e2e` package root.
String _repoRoot() {
  Directory dir = _e2ePackageRoot();
  for (var i = 0; i < 8; i++) {
    if (Directory('${dir.path}/distributions').existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  throw StateError('cannot find the repository root above ${dir.path}');
}

void _copyDir(Directory source, Directory target) {
  target.createSync(recursive: true);
  for (final entity in source.listSync()) {
    final name = entity.path.split(Platform.pathSeparator).last;
    final dest = '${target.path}${Platform.pathSeparator}$name';
    if (entity is Directory) {
      _copyDir(entity, Directory(dest));
    } else if (entity is File) {
      entity.copySync(dest);
    }
  }
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The daemon composition and lifecycle (docs/spec/deployment.md, sections
/// 18.1–18.2; docs/plan/M4.md Step 9): configuration merge, the
/// single-instance lock, the Step 5 resource ports wired to real services, and
/// the SIGTERM shutdown sequence.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

import '../application/agent_fakes.dart';
import '../application/extension_fakes.dart';

/// A [LlmPort] whose first turn requests [toolName] and whose second turn
/// finishes, so a run reaches an active tool call.
LlmPort _llmRequestingTool(String toolName) => FakeLlm((call, messages) {
  if (call == 0) {
    final toolCall = ToolCall.valid(id: 'c1', name: toolName, input: const {});
    return Turn('', Message.assistant('', [toolCall]), [toolCall]);
  }
  return Turn('done', Message.assistant('done'), const []);
});

void main() {
  late Directory home;

  setUp(() async {
    applyBlocDefaults();
    home = await Directory.systemTemp.createTemp('daemon_test_');
  });

  tearDown(() async {
    if (getIt.isRegistered<HiveJournal>()) {
      await getIt<HiveJournal>().close();
    }
    await getIt.reset();
    if (home.existsSync()) {
      await home.delete(recursive: true);
    }
  });

  HomePaths paths() => HomePaths.resolve(alterioneHome: home.path);

  // A merged-config profile map that `ProfileLoader.parse` accepts and that
  // matches [_profile] (so the daemon's own registry and the test agree).
  DaemonConfig config() => const DaemonConfig(
    layers: {},
    profile: {
      'id': 'assistant',
      'model': 'local',
      'prompt': 'assistant',
      'tools': ['ext__echo'],
      'risk_rules': {'read': 'allow'},
    },
  );

  group('configuration merge order', () {
    test('defaults < file < env < cli, last wins', () {
      const loader = DaemonConfigLoader();

      final config = loader.load(
        fileYaml: 'mode: local\napi:\n  bind: 0.0.0.0\n  port: 1000\n',
        environment: const {
          'ALTERIONE_MODE': 'remote',
          'ALTERIONE_PORT': '2000',
        },
        cliFlags: const {'port': '3000'},
      );

      // env overrides file...
      expect(config.mode, 'remote');
      // cli overrides env for the port...
      expect(config.bindPort, 3000);
      // ...while the file value the cli did not touch survives.
      expect(config.bindHost, '0.0.0.0');
    });

    test('an empty layer leaves the lower layers intact', () {
      const loader = DaemonConfigLoader();

      final config = loader.load(fileYaml: 'api:\n  port: 8080\n');

      expect(config.bindPort, 8080);
      expect(config.mode, 'local');
      expect(config.bindHost, '127.0.0.1');
    });

    test('reads the daily spending limit from the daily block', () {
      const loader = DaemonConfigLoader();

      final config = loader.load(fileYaml: 'daily:\n  max_tokens: 500000\n');

      expect(config.dailyTokenLimit, 500000);
    });

    test('a missing daily block leaves the limit unset', () {
      const loader = DaemonConfigLoader();

      final config = loader.load(fileYaml: 'mode: local\n');

      expect(config.dailyTokenLimit, isNull);
    });
  });

  group('default server info', () {
    test(
      'Daemon.load without an injected ServerInfo advertises protocol_version '
      'on GET /v1/info',
      () async {
        // The production composition root (runtime/bin) calls Daemon.load with
        // no serverInfo, so the default must carry the major version clients
        // check on connect (docs/spec/api.md, section 16.5); a missing one
        // makes `alterione doctor` fail against a healthy daemon (#252).
        final profile = File(
          '${paths().config}/profiles/${DaemonConfigLoader.profileFileName}',
        )..createSync(recursive: true);
        profile.writeAsStringSync(
          'id: assistant\n'
          'model: local\n'
          'prompt: assistant\n'
          'tools: [ext__echo]\n'
          'risk_rules:\n'
          '  read: allow\n',
        );

        final daemon = await Daemon.load(paths: paths(), environment: const {});
        await daemon.start(
          llm: FakeLlm(
            (call, messages) =>
                Turn('done', Message.assistant('done'), const []),
          ),
        );
        addTearDown(daemon.stop);

        final response = await _request(daemon.port, 'GET', 'v1/info');
        expect(response.status, 200);
        final body = jsonDecode(response.body) as Map<String, Object?>;
        expect(body['protocol_version'], 1);
      },
    );
  });

  group('single-instance lock', () {
    test('a second acquire while the first holds it is refused', () {
      final first = InstanceLock.acquire(paths().data);
      expect(first, isA<LockAcquired>());

      final second = InstanceLock.acquire(paths().data);
      expect(second, isA<LockHeld>());
      expect((second as LockHeld).message, contains('already running'));

      (first as LockAcquired).lock.release();
      // After release a new acquire succeeds.
      final third = InstanceLock.acquire(paths().data);
      expect(third, isA<LockAcquired>());
      (third as LockAcquired).lock.release();
    });

    test('start throws a clear error when the lock is already held', () async {
      // Hold the lock as another instance would.
      final held = InstanceLock.acquire(paths().data);
      expect(held, isA<LockAcquired>());

      final daemon = Daemon(
        paths: paths(),
        config: config(),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
      );

      // The second instance fails to start with a clear, non-zero-exit message
      // (the bin maps the StateError to a non-zero exit code, Step 11).
      expect(
        () => daemon.start(llm: _llmRequestingTool('ext__echo')),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('already running'),
          ),
        ),
      );
      (held as LockAcquired).lock.release();
    });
  });

  group('profile tool_risks validation at startup', () {
    Daemon daemonFor(DaemonConfig config) => Daemon(
      paths: paths(),
      config: config,
      serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
    );

    test(
      'a risk-lowering override fails start, frees the lock, and resets DI',
      () async {
        // The registry tool `echo` declares `write`; the profile lowers it to
        // `read`, which is rejected at startup (section 14.3).
        final tool = _OneCallTool(fakeSpec('echo', risk: Risk.write), 'ok');
        final daemon = daemonFor(
          const DaemonConfig(
            layers: {},
            profile: {
              'id': 'assistant',
              'model': 'local',
              'prompt': 'assistant',
              'tools': ['ext__echo'],
              'risk_rules': {'read': 'allow'},
              'tool_risks': {'echo': 'read'},
            },
          ),
        );

        await expectLater(
          daemon.start(
            llm: _llmRequestingTool('ext__echo'),
            toolRegistry: _OneToolRegistry(tool),
          ),
          throwsA(
            isA<ConfigurationException>().having(
              (error) => error.message,
              'message',
              contains('lower than its declared risk'),
            ),
          ),
        );

        // The failed start released the instance lock, not leaked it.
        final reacquired = InstanceLock.acquire(paths().data);
        expect(reacquired, isA<LockAcquired>());
        (reacquired as LockAcquired).lock.release();

        // The container was reset: a fresh daemon on the same home starts.
        final retry = daemonFor(config());
        await retry.start(
          llm: _llmRequestingTool('ext__echo'),
          toolRegistry: _OneToolRegistry(_OneCallTool(fakeSpec('echo'), 'ok')),
        );
        addTearDown(retry.stop);
        expect(retry.isAcceptingRuns, isTrue);
      },
    );

    test('a non-lowering or unknown-tool override starts', () async {
      // `echo` is raised to `external` (higher) and `ghost` is not in the
      // registry (no declared risk to compare), so neither is rejected.
      final tool = _OneCallTool(fakeSpec('echo', risk: Risk.write), 'ok');
      final daemon = daemonFor(
        const DaemonConfig(
          layers: {},
          profile: {
            'id': 'assistant',
            'model': 'local',
            'prompt': 'assistant',
            'tools': ['ext__echo'],
            'risk_rules': {'read': 'allow'},
            'tool_risks': {'echo': 'external', 'ghost': 'read'},
          },
        ),
      );

      await daemon.start(
        llm: _llmRequestingTool('ext__echo'),
        toolRegistry: _OneToolRegistry(tool),
      );
      addTearDown(daemon.stop);
      expect(daemon.isAcceptingRuns, isTrue);
    });
  });

  group('Step 5 ports wired to real services', () {
    test('a createRun through the port runs via RunService', () async {
      final daemon = Daemon(
        paths: paths(),
        config: config(),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
      );
      await daemon.start(llm: _llmRequestingTool('ext__echo'));
      addTearDown(daemon.stop);

      final view = await daemon.runs.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );

      expect(view.id, startsWith('run-'));
      // The run executed through RunService and reached a terminal state.
      final after = await _awaitState(daemon.runs, view.id, RunState.completed);
      expect(after.state, RunState.completed);
    });
  });

  group('SIGTERM shutdown sequence', () {
    test(
      'during an active tool call: in-flight finishes, shutdown, lock freed',
      () async {
        // A tool that blocks until the test releases it, so the run is mid-call
        // when stop() begins.
        final gate = Completer<void>();
        final tool = _BlockingTool(fakeSpec('echo'), gate);
        final daemon = Daemon(
          paths: paths(),
          config: config(),
          serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
          shutdownTimeout: const Duration(seconds: 5),
        );
        await daemon.start(
          llm: _llmRequestingTool('ext__echo'),
          toolRegistry: _OneToolRegistry(tool),
        );

        final runs = <AgentEvent>[];
        getIt<StatePublisher>().subscribe(StateTopic.runs).listen(runs.add);

        final view = await daemon.runs.createRun(
          const RunCreateRequest(profile: 'assistant', input: 'hi'),
        );
        // Let the run reach the blocking tool call.
        await Future<void>.delayed(const Duration(milliseconds: 50));

        // Begin the shutdown; it blocks on the active run.
        final stopping = daemon.stop();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 1. The daemon is no longer accepting runs (the 503 guard is live; the
        //    HTTP route test in resources_test covers the wire response).
        expect(daemon.isAcceptingRuns, isFalse);

        // 2. The in-flight call finishes: release the tool, the run completes.
        gate.complete();
        await stopping;

        // 3. The run finished (completed in time, not interrupted).
        final finished = runs.whereType<RunFinished>().toList();
        expect(finished, isNotEmpty);
        expect(finished.last.state, RunState.completed.name);

        // 4. server.shutdown was published.
        expect(runs.whereType<ServerShutdown>(), isNotEmpty);

        // 6. The lock was released: a new daemon can acquire it.
        expect(InstanceLock.acquire(paths().data), isA<LockAcquired>());
        expect(view.id, startsWith('run-'));
      },
    );

    test('an unfinished run is marked interrupted at the timeout', () async {
      // A tool that never completes: the shutdown times out and marks the run
      // interrupted.
      final tool = _BlockingTool(fakeSpec('echo'), Completer<void>());
      final daemon = Daemon(
        paths: paths(),
        config: config(),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
        shutdownTimeout: const Duration(milliseconds: 50),
      );
      await daemon.start(
        llm: _llmRequestingTool('ext__echo'),
        toolRegistry: _OneToolRegistry(tool),
      );

      final runs = <AgentEvent>[];
      getIt<StatePublisher>().subscribe(StateTopic.runs).listen(runs.add);

      await daemon.runs.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      await tool.entered.future;

      await daemon.stop();

      final finished = runs.whereType<RunFinished>().toList();
      expect(finished, isNotEmpty);
      expect(finished.last.state, RunState.interrupted.name);
      expect(finished.where((e) => e.state == RunState.failed.name), isEmpty);
      // The lock was released even on the forced path.
      expect(InstanceLock.acquire(paths().data), isA<LockAcquired>());
    });
  });

  group('platform stop signal (T20)', () {
    test('the stop source triggers the graceful shutdown', () async {
      final controller = StreamController<void>.broadcast();
      final stopSignal = _ControllerStopSignal(controller);
      final daemon = Daemon(
        paths: paths(),
        config: config(),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
      );
      await daemon.start(
        llm: _llmRequestingTool('ext__echo'),
        stopSignal: stopSignal,
      );
      expect(daemon.isAcceptingRuns, isTrue);

      // The IPC stop endpoint fires (no SIGTERM involved).
      controller.add(null);
      await daemon.stopped.timeout(const Duration(seconds: 2));

      expect(daemon.isAcceptingRuns, isFalse);
      // The lock was released by the graceful shutdown.
      expect(InstanceLock.acquire(paths().data), isA<LockAcquired>());
      await controller.close();
    });
  });

  group('graceful shutdown via the IPC stop endpoint (M9 Step 8)', () {
    test('the six-step sequence is observed on the IpcStopSignal path', () async {
      // A tool that parks until the shutdown timeout abandons it, so the run is
      // mid-call when the IPC endpoint fires. The short timeout keeps the test
      // deterministic without a real 30 s sleep.
      final tool = _BlockingTool(fakeSpec('echo'), Completer<void>());
      final stopSignal = await IpcStopSignal.bind();
      final daemon = Daemon(
        paths: paths(),
        config: config(),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
        shutdownTimeout: const Duration(milliseconds: 50),
      );
      await daemon.start(
        llm: _llmRequestingTool('ext__echo'),
        toolRegistry: _OneToolRegistry(tool),
        stopSignal: stopSignal,
      );
      // Keep a handle on the extensions bloc so its close (step 5) is observable.
      final extensions = getIt<ExtensionsBloc>();

      final runs = <AgentEvent>[];
      getIt<StatePublisher>().subscribe(StateTopic.runs).listen(runs.add);

      final view = await daemon.runs.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      // Let the run reach the parked tool call.
      await tool.entered.future;
      expect(daemon.isAcceptingRuns, isTrue);

      // Fire the IPC stop endpoint the way the Windows logon-task stop helper
      // does: a single loopback connection (no SIGTERM involved).
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        stopSignal.port,
      );
      addTearDown(socket.close);
      socket.destroy();

      // 1. The 503 shutting_down guard is live while the stop is in progress.
      final stopping = daemon.stopped.timeout(const Duration(seconds: 2));
      final guarded = await _awaitShutdownGuard(daemon.port);
      expect(guarded.status, 503);
      expect(guarded.body, ApiErrorCode.shuttingDown);

      await stopping;

      // 2 + 3. The tool never finished, so the timeout abandoned it and the
      // unfinished run is marked interrupted (RunFinished interrupted).
      final finished = runs.whereType<RunFinished>().toList();
      expect(finished, isNotEmpty);
      expect(finished.last.state, RunState.interrupted.name);
      expect(finished.where((e) => e.state == RunState.failed.name), isEmpty);
      expect(view.id, startsWith('run-'));

      // 4. server.shutdown was published.
      expect(runs.whereType<ServerShutdown>(), isNotEmpty);

      // 5. Extensions were unloaded (the bloc is closed).
      expect(extensions.isClosed, isTrue);

      // 6. Hive was flushed/closed and the instance lock released: a new daemon
      // can acquire it.
      expect(getIt.isRegistered<HiveJournal>(), isFalse);
      expect(InstanceLock.acquire(paths().data), isA<LockAcquired>());
    });
  });

  group('approvals through the API (M9 Step 7)', () {
    test('the default API channel is listed and resumes on a decision', () async {
      // No channel is injected: the daemon must build its default
      // `ApiApprovalChannel`, so the `ask` stays `ask` and waits for the API
      // instead of denying immediately (docs/adr/0045-api-approval-transport.md).
      final tool = _OneCallTool(fakeSpec('save', risk: Risk.write), 'ok');
      final daemon = Daemon(
        paths: paths(),
        config: const DaemonConfig(
          layers: {},
          profile: {
            'id': 'assistant',
            'model': 'local',
            'prompt': 'assistant',
            'tools': ['ext__save'],
            'risk_rules': {'read': 'allow', 'write': 'ask'},
          },
        ),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
      );
      await daemon.start(
        llm: _llmRequestingTool('ext__save'),
        toolRegistry: _OneToolRegistry(tool),
      );
      addTearDown(daemon.stop);

      final token = TokenStore(paths().config).readExisting()!;

      final view = await daemon.runs.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      // The run blocks in `waitingApproval` until the owner answers over HTTP.
      final approvalId = await _awaitPendingApproval(daemon.port, token);

      final decided = await _request(
        daemon.port,
        'POST',
        'v1/approvals/$approvalId',
        token: token,
        body: {'approved': true},
      );
      expect(decided.status, 200);

      final done = await _awaitState(daemon.runs, view.id, RunState.completed);
      expect(done.state, RunState.completed);
      // The approved tool actually ran, exactly once.
      expect(tool.calls, 1);

      // The decision is delivered once: a second one is a conflict.
      final second = await _request(
        daemon.port,
        'POST',
        'v1/approvals/$approvalId',
        token: token,
        body: {'approved': false},
      );
      expect(second.status, 409);
    });

    test('a silent injected channel lets the API decision resume the run', () async {
      // A write-risk tool and a profile that answers `ask`, so the run blocks
      // in `waitingApproval`. The injected channel never answers; the API
      // decision still resumes the run through the bloc, proving the HTTP path
      // does not depend on the injected channel returning.
      final tool = _OneCallTool(fakeSpec('save', risk: Risk.write), 'ok');
      final daemon = Daemon(
        paths: paths(),
        config: const DaemonConfig(
          layers: {},
          profile: {
            'id': 'assistant',
            'model': 'local',
            'prompt': 'assistant',
            'tools': ['ext__save'],
            'risk_rules': {'read': 'allow', 'write': 'ask'},
          },
        ),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
      );
      await daemon.start(
        llm: _llmRequestingTool('ext__save'),
        toolRegistry: _OneToolRegistry(tool),
        // A channel that never answers: the owner's answer comes from the API.
        approvalChannel: FakeApprovalChannel(true, never: true),
      );
      addTearDown(daemon.stop);

      final token = TokenStore(paths().config).readExisting()!;

      final view = await daemon.runs.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      // The run blocks in `waitingApproval`: the channel is silent, so the
      // pending approval appears and stays until it is decided.
      final approvalId = await _awaitPendingApproval(daemon.port, token);

      // The owner approves through the API: the decision reaches the live
      // channel and the run resumes.
      final decided = await _request(
        daemon.port,
        'POST',
        'v1/approvals/$approvalId',
        token: token,
        body: {'approved': true},
      );
      expect(decided.status, 200);

      final done = await _awaitState(daemon.runs, view.id, RunState.completed);
      expect(done.state, RunState.completed);
      // The approved tool actually ran.
      expect(tool.calls, 1);
    });

    test('a second decision on the same approval gets 409', () async {
      final tool = _OneCallTool(fakeSpec('save', risk: Risk.write), 'ok');
      final daemon = Daemon(
        paths: paths(),
        config: const DaemonConfig(
          layers: {},
          profile: {
            'id': 'assistant',
            'model': 'local',
            'prompt': 'assistant',
            'tools': ['ext__save'],
            'risk_rules': {'read': 'allow', 'write': 'ask'},
          },
        ),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
      );
      await daemon.start(
        llm: _llmRequestingTool('ext__save'),
        toolRegistry: _OneToolRegistry(tool),
        approvalChannel: FakeApprovalChannel(true, never: true),
      );
      addTearDown(daemon.stop);

      final token = TokenStore(paths().config).readExisting()!;
      await daemon.runs.createRun(
        const RunCreateRequest(profile: 'assistant', input: 'hi'),
      );
      final approvalId = await _awaitPendingApproval(daemon.port, token);

      final first = await _request(
        daemon.port,
        'POST',
        'v1/approvals/$approvalId',
        token: token,
        body: {'approved': true},
      );
      expect(first.status, 200);

      final second = await _request(
        daemon.port,
        'POST',
        'v1/approvals/$approvalId',
        token: token,
        body: {'approved': false},
      );
      expect(second.status, 409);
    });
  });

  group('extension signing wired at startup', () {
    test('the real verifier and approval reader are installed', () async {
      final configDir = Directory('${home.path}/.config/alterione');
      await configDir.create(recursive: true);
      final signer = ExtensionSigner();
      final pair = await signer.generateKeyPair();
      await File('${configDir.path}/trust.yaml').writeAsString(
        'keys:\n  - key_id: owner\n    public_key: ${pair.publicKey}\n',
      );
      final extensionsDir = Directory('${configDir.path}/extensions');
      await extensionsDir.create(recursive: true);
      await File('${extensionsDir.path}/weather.yaml')
          .writeAsString('permissions:\n  - net:api.open-meteo.com\n');

      final daemon = Daemon(
        paths: paths(),
        config: config(),
        serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
      );
      await daemon.start(llm: _llmRequestingTool('ext__echo'));
      addTearDown(daemon.stop);

      expect(getIt<ManifestVerifier>(), isA<SignedManifestVerifier>());
      expect(getIt<ApprovalReader>(), isA<ApprovalLoader>());
      expect(
        daemon.extensionTrustStatus?.state,
        ExtensionTrustState.configured,
      );

      // The real verifier checks a signed sidecar against the trust file.
      final moduleDir = await Directory.systemTemp.createTemp('daemon_ext_');
      addTearDown(() async {
        if (moduleDir.existsSync()) await moduleDir.delete(recursive: true);
      });
      final bytes = utf8.encode('module bytes');
      final module = File('${moduleDir.path}/weather.aot')
        ..writeAsBytesSync(bytes);
      final manifestJson = _extensionManifestJson(
        id: 'weather',
        sha256: sha256Hex(bytes),
        keyId: 'owner',
      );
      manifestJson['signature'] = await signer.sign(
        manifestJson,
        privateKey: pair.privateKey,
      );
      File('${module.path}.json').writeAsStringSync(jsonEncode(manifestJson));

      final manifest = await getIt<ManifestVerifier>().verify(module.uri);
      expect(manifest.id, 'weather');

      // The real approval reader reads `extensions/<id>.yaml`.
      final approval = getIt<ApprovalReader>().read(manifest);
      expect(approval.permissions.granted, {'net:api.open-meteo.com'});
    });

    test(
      'a daemon without extension files still starts, fail-closed',
      () async {
        final daemon = Daemon(
          paths: paths(),
          config: config(),
          serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
        );
        await daemon.start(llm: _llmRequestingTool('ext__echo'));
        addTearDown(daemon.stop);

        expect(daemon.isAcceptingRuns, isTrue);
        expect(getIt<ManifestVerifier>(), isA<SignedManifestVerifier>());
        expect(
          daemon.extensionTrustStatus?.state,
          ExtensionTrustState.notConfigured,
        );
      },
    );
  });

  group('extensions resource', () {
    test('load resolves a relative data path to an absolute module URI', () async {
      // A relative ALTERIONE_HOME is legal; the route must not hand a relative
      // URI to Isolate.spawnUri, which would resolve it against bundle/bin/.
      final relativeRoot = Directory(
        '.dart_tool/daemon_relative_home_'
        '${DateTime.now().microsecondsSinceEpoch}',
      )..createSync(recursive: true);
      addTearDown(() {
        if (relativeRoot.existsSync()) {
          relativeRoot.deleteSync(recursive: true);
        }
      });
      final HomePaths relativePaths = HomePaths.resolve(
        alterioneHome: relativeRoot.path,
      );
      expect(
        relativePaths.data.startsWith(Platform.pathSeparator),
        isFalse,
        reason: 'the test needs a relative data path',
      );
      final module = File('${relativePaths.data}/extensions/weather.aot')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final transport = FakeExtensionTransport(
        loaded: FakeLoadedExtension(
          manifest: ExtensionManifest(
            id: 'weather',
            version: '1.0.0',
            contract: '2.0.0',
            sdk: '3.14.0',
            target: 'linux-x64',
            provides: ExtensionProvides(
              tools: const <String>[],
              triggers: const <String>[],
              channels: const <String>[],
              context: const <String>[],
              memoryBackend: false,
              skills: const <String>[],
            ),
            permissions: const <String>[],
            sha256: 'abc123',
            signature: 'deadbeef',
          ),
          events: const Stream<AgentEvent>.empty(),
        ),
      );
      final bloc = ExtensionsBloc(transport: transport);
      addTearDown(bloc.close);
      final resource = ExtensionsResource(bloc, relativePaths);

      final result = await resource.loadExtension('weather');
      expect(result, isA<ExtensionActionApplied>());

      await _awaitRegistryState(bloc, 'weather', ExtensionLifecycle.loaded);
      expect(transport.spawnCalls, hasLength(1));
      final spawnUri = transport.spawnCalls.single;
      expect(spawnUri.isAbsolute, isTrue);
      expect(spawnUri, File(module.path).absolute.uri);
    });
  });
}

/// Polls [bloc] until [id] reaches [lifecycle], or fails after a short wait.
Future<void> _awaitRegistryState(
  ExtensionsBloc bloc,
  String id,
  ExtensionLifecycle lifecycle,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (DateTime.now().isBefore(deadline)) {
    if (bloc.state.registry[id] == lifecycle) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('$id did not reach ${lifecycle.name}');
}

/// Polls [registry] until run [id] reaches [state], or 2 s elapse.
Future<RunView> _awaitState(
  RunRegistry registry,
  String id,
  RunState state,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (DateTime.now().isBefore(deadline)) {
    final view = await registry.getRun(id);
    if (view != null && view.state == state) return view;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return (await registry.getRun(id))!;
}

/// Polls the approvals resource until one is pending and returns its id.
Future<String> _awaitPendingApproval(int port, String token) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final listed = await _request(
      port,
      'GET',
      'v1/approvals?pending=true',
      token: token,
    );
    final pending =
        (jsonDecode(listed.body) as Map<String, Object?>)['approvals']
            as List<Object?>;
    if (pending.isNotEmpty) {
      return (pending.single as Map<String, Object?>)['id'] as String;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('no pending approval appeared');
}

/// Polls the daemon's `POST /v1/runs` until the shutdown guard answers, and
/// returns the first `503 shutting_down` response.
///
/// The guard flips synchronously inside [Daemon.stop], but the stop is driven
/// from the IPC endpoint's event loop, so the request may race the flip.
Future<({int status, String body})> _awaitShutdownGuard(int port) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (DateTime.now().isBefore(deadline)) {
    final response = await _request(
      port,
      'POST',
      'v1/runs',
      body: const {'profile': 'assistant', 'input': 'hi'},
    );
    if (response.status == 503) return response;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('the shutdown guard never answered 503');
}

/// A [ToolPort] whose [call] completes only when [gate] does.
final class _BlockingTool(
  @override final ToolSpec spec,
  final Completer<void> gate,
) implements ToolPort {
  /// Completes when [call] is entered.
  final Completer<void> entered = Completer<void>();

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async {
    if (!entered.isCompleted) entered.complete();
    await gate.future;
    return 'ok';
  }
}

/// A [ToolRegistry] that returns a single [tool] for every step.
final class _OneToolRegistry(final ToolPort tool) implements ToolRegistry {
  @override
  ToolSet snapshot(String profile) => ToolSet([tool]);
}

/// A [ToolPort] that records its calls and returns [output].
final class _OneCallTool(final ToolSpec _spec, final String _output)
    implements ToolPort {
  /// Number of [call]s.
  int calls = 0;

  @override
  ToolSpec get spec => _spec;

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async {
    calls++;
    return _output;
  }
}

/// Issues one HTTP request against the daemon and returns the status and body.
Future<({int status, String body})> _request(
  int port,
  String method,
  String path, {
  String? token,
  Object? body,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(
      method,
      Uri.parse('http://localhost:$port/$path'),
    );
    request.headers.set('host', 'localhost');
    if (token != null) request.headers.set('authorization', 'Bearer $token');
    if (body != null) {
      final encoded = jsonEncode(body);
      request.headers.contentLength = encoded.length;
      request.write(encoded);
    }
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: text);
  } finally {
    client.close();
  }
}

/// A [StopSignal] backed by a [StreamController] the test drives.
final class _ControllerStopSignal implements StopSignal {
  new(this._controller);

  final StreamController<void> _controller;

  @override
  Stream<void> get onStop => _controller.stream;

  @override
  Future<void> close() async {
    if (!_controller.isClosed) await _controller.close();
  }
}

/// A complete manifest JSON for the daemon's real-verifier test.
Map<String, Object?> _extensionManifestJson({
  required String id,
  required String sha256,
  required String keyId,
}) => <String, Object?>{
  'id': id,
  'version': '1.0.0',
  'contract': '2.0.0',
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
  'permissions': <String>['net:api.open-meteo.com'],
  'sha256': sha256,
  'signature': '',
  'key_id': keyId,
};

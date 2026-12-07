// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `IsolateExtensionTransport` (docs/spec/extensions.md, sections 11.1–11.3;
/// ADR-0007): handshake, call correlation, handshake timeout, unknown-frame
/// rejection, observation frames, and pause/resume backpressure.
///
/// The host here runs on the JIT VM (`dart test`), which can only spawn a
/// source module; the real AOT-snapshot path needs an AOT-compiled host and is
/// the build/e2e path (Steps 10/13, ADR-0007). Each module below is a minimal
/// inline isolate that speaks the exact frame shapes the SDK's `runExtension`
/// uses (`hello`/`call`/`call.result`/`call.error`/`cancel`, plus `event`),
/// so the test does not depend on the AOT toolchain.
library;

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

import '../../application/agent_fakes.dart';

/// A module that greets, echoes `call` as `call.result`, can emit one
/// observation `event` on demand, and closes on `exit`.
const _echoModule = r'''
import 'dart:isolate';

void main(List<String> args, SendPort host) {
  final port = ReceivePort();
  host.send(<String, Object?>{'kind': 'hello', 'port': port.sendPort});
  port.listen((Object? message) {
    if (message is! Map<String, Object?>) return;
    switch (message['kind']) {
      case 'call':
        if (message['tool'] == 'emit') {
          host.send(<String, Object?>{
            'kind': 'event',
            'event': <String, Object?>{
              'type': 'run.started',
              'at': DateTime.now().toUtc().toIso8601String(),
              'run_id': 'r1',
              'profile': 'test',
            },
          });
        }
        host.send(<String, Object?>{
          'kind': 'call.result',
          'id': message['id'],
          'output': <String, Object?>{'tool': message['tool'], 'input': message['input']},
        });
      case 'exit':
        port.close();
    }
  });
}
''';

/// A module that never sends `hello` (it just idles), for the timeout test.
const _silentModule = r'''
import 'dart:isolate';

void main(List<String> args, SendPort host) {
  final port = ReceivePort();
  port.listen((Object? _) {});
}
''';

/// A module whose first frame is an unknown kind, for the rejection test.
const _unknownKindModule = r'''
import 'dart:isolate';

void main(List<String> args, SendPort host) {
  host.send(<String, Object?>{'kind': 'bogus'});
}
''';

/// A module that, on receiving a `resync_required` frame, reports it back as an
/// observation `event` so the host can assert the frame reached the extension.
const _resyncProbeModule = r'''
import 'dart:isolate';

void main(List<String> args, SendPort host) {
  final port = ReceivePort();
  host.send(<String, Object?>{'kind': 'hello', 'port': port.sendPort});
  port.listen((Object? message) {
    if (message is! Map<String, Object?>) return;
    if (message['kind'] == 'resync_required') {
      host.send(<String, Object?>{
        'kind': 'event',
        'event': <String, Object?>{
          'type': 'run.started',
          'at': DateTime.now().toUtc().toIso8601String(),
          'run_id': 'resync:${message['topic']}',
          'profile': 'test',
        },
      });
    }
  });
}
''';

/// A module that echoes every observation `event` frame it receives back to the
/// host as an `event`, so the host can assert the snapshot and live events the
/// extension was piped.
const _snapshotProbeModule = r'''
import 'dart:isolate';

void main(List<String> args, SendPort host) {
  final port = ReceivePort();
  host.send(<String, Object?>{'kind': 'hello', 'port': port.sendPort});
  port.listen((Object? message) {
    if (message is! Map<String, Object?>) return;
    if (message['kind'] == 'event') {
      host.send(<String, Object?>{'kind': 'event', 'event': message['event']});
    }
  });
}
''';

/// A module that, on a `call` frame, sends a `host.request` to the host and
/// replies to the original call with the host's `host.result`/`host.error`
/// payload, so the test can assert the round-trip through the run's host
/// (ADR-0030, ADR-0048). The op and args come from the call's tool and input;
/// the request and reply reuse the call id so concurrent calls stay correlated.
const _hostCallModule = r'''
import 'dart:isolate';

void main(List<String> args, SendPort host) {
  final port = ReceivePort();
  host.send(<String, Object?>{'kind': 'hello', 'port': port.sendPort});
  port.listen((Object? message) {
    if (message is! Map<String, Object?>) return;
    switch (message['kind']) {
      case 'call':
        host.send(<String, Object?>{
          'kind': 'host.request',
          'id': message['id'],
          'op': message['tool'],
          'args': message['input'],
        });
      case 'host.result':
        host.send(<String, Object?>{
          'kind': 'call.result',
          'id': message['id'],
          'output': <String, Object?>{'ok': message['result']},
        });
      case 'host.error':
        host.send(<String, Object?>{
          'kind': 'call.result',
          'id': message['id'],
          'output': <String, Object?>{'err': message['code']},
        });
    }
  });
}
''';

/// A module that uses the real SDK `runExtension`: it reads its `mcp` block in
/// `register` (which the SDK defers until the first non-`config` frame) and
/// registers a tool that returns the block, so the test can assert the block
/// the host delivered in a `config` frame after `hello` reached `register`
/// (M8 Step 4).
const _configProbeModule = r'''
import 'dart:isolate';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';

void main(List<String> args, SendPort host) {
  runExtension(host, (ctx) {
    final raw = ctx.config('mcp');
    final mcp = raw is Map ? Map<String, Object?>.from(raw) : null;
    ctx.tool(
      ToolSpec.defaults(
        name: 'getConfig',
        llmName: 'test__getConfig',
        description: 'returns the mcp block',
        risk: Risk.external,
      ),
      (input) async => mcp,
    );
  });
}
''';

/// A module that writes a marker file from `main` and then greets. If the host
/// spawns it, the marker appears; the pre-spawn verification test asserts it
/// does not.
const _markerModule = r'''
import 'dart:io';
import 'dart:isolate';

void main(List<String> args, SendPort host) {
  File('%MARKER%').writeAsStringSync('spawned');
  final port = ReceivePort();
  host.send(<String, Object?>{'kind': 'hello', 'port': port.sendPort});
  port.listen((Object? _) {});
}
''';

Future<File> _writeModule(String source) async {
  final dir = await Directory.systemTemp.createTemp('m5_iso_transport');
  return File('${dir.path}/module.dart')..writeAsStringSync(source);
}

/// A [ManifestVerifier] that accepts every module and returns a fixed manifest.
final class _AcceptingVerifier implements ManifestVerifier {
  new({this.id = 'test', this.observes = const <String>[]});

  final String id;
  final List<String> observes;

  @override
  Future<ExtensionManifest> verify(Uri module) async => ExtensionManifest(
    id: id,
    version: '1.0.0',
    contract: '0.3.0',
    sdk: '3.14.0',
    target: 'linux-x64',
    provides: ExtensionProvides(
      tools: const ['echo'],
      triggers: const [],
      channels: const [],
      context: const [],
      memoryBackend: false,
      skills: const [],
    ),
    permissions: const [],
    sha256: 'abc',
    signature: 'sig',
    observes: observes,
  );
}

/// An [ApprovalReader] that grants a fixed set of observed topics, standing in
/// for the owner's `extensions/<id>.yaml`.
final class _GrantingApprovals implements ApprovalReader {
  new(this._granted);

  final Set<String> _granted;

  @override
  EffectiveApproval read(ExtensionManifest manifest) => EffectiveApproval(
    EffectivePermissions(const <String>{}),
    _granted,
    const <String>{},
  );
}

/// A [HostApiFactory] that records each build and returns a `dart:io`-backed
/// host rooted at [root], so a test can assert which run and grant served a
/// request and whether a replaced host was closed.
final class _RecordingHostFactory implements HostApiFactory {
  new(this.root);

  final String? root;
  final List<({String id, Set<String> granted})> builds = [];
  final List<_CloseProbe> probes = [];

  @override
  HostApi build(String extensionId, EffectiveApproval approval) {
    builds.add((id: extensionId, granted: approval.permissions.granted));
    final probe = _CloseProbe();
    probes.add(probe);
    return DaemonHostApiFactory(
      root: root,
      secrets: const FailClosedSecretStore(),
      net: const FailClosedHostNet(),
      memory: const FailClosedMemoryPort(),
      journal: FakeJournal(),
      http: probe,
    ).build(extensionId, approval);
  }
}

/// A [HostHttpClient] that only records [closeAll], so a test can observe a
/// cached host being closed when its scope changes.
final class _CloseProbe implements HostHttpClient {
  int closeAllCount = 0;

  @override
  Future<({HostHttpHandle handle, HostHttpResponse response})> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
  }) => Future.error(const InvalidRequestException('no http configured'));

  @override
  Future<HostHttpRead> readBody(
    HostHttpHandle handle, {
    int maxBytes = 65536,
  }) => Future.error(const InvalidRequestException('no http configured'));

  @override
  Future<void> close(HostHttpHandle handle) =>
      Future.error(const InvalidRequestException('no http configured'));

  @override
  void closeAll() => closeAllCount++;
}

RunHostScope _scope({
  required HostApiFactory factory,
  String? root,
  String runId = 'run-0',
}) => RunHostScope(
  runId: RunId(runId),
  root: root,
  factory: factory,
  builtInExtensionId: 'workspace',
  builtInApproval: workspaceHostApproval(
    root: root ?? '/repo',
    shellAllowlist: const <List<String>>[],
  ),
);

Future<Object?> _callInScope(
  LoadedExtension loaded,
  RunHostScope scope,
  String tool, [
  Map<String, Object?> input = const {},
]) => RunHostScope.run(
  scope: scope,
  body: () => loaded.call(tool, input, CancelToken()),
);

Future<LoadedExtension> _spawnHost(File module, {String id = 'test'}) async {
  final transport = IsolateExtensionTransport(
    verifier: _AcceptingVerifier(id: id),
  );
  return await transport.spawn(
    uri: module.uri,
    handshakeTimeout: const Duration(seconds: 5),
  );
}

Future<Directory> _tempDir(String label) async {
  final dir = await Directory.systemTemp.createTemp('host_scope_$label');
  addTearDown(() => dir.delete(recursive: true));
  return dir;
}

void main() {
  group('IsolateExtensionTransport handshake', () {
    test('completes hello and serves a call -> call.result', () async {
      final module = await _writeModule(_echoModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(),
      );

      final loaded = await transport.spawn(
        uri: module.uri,
        handshakeTimeout: const Duration(seconds: 5),
      );

      expect(loaded.manifest.id, 'test');
      final output = await loaded.call('echo', {'x': 1}, CancelToken());
      expect(output, {
        'tool': 'echo',
        'input': {'x': 1},
      });

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test(
      'handshake timeout kills the isolate and throws ExtensionTimeout',
      () async {
        final module = await _writeModule(_silentModule);
        final transport = IsolateExtensionTransport(
          verifier: _AcceptingVerifier(),
        );

        await expectLater(
          transport.spawn(
            uri: module.uri,
            handshakeTimeout: const Duration(milliseconds: 100),
          ),
          throwsA(isA<ExtensionTimeout>()),
        );

        await module.parent.delete(recursive: true);
      },
    );

    test('an unknown first frame kind is rejected', () async {
      final module = await _writeModule(_unknownKindModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(),
      );

      await expectLater(
        transport.spawn(
          uri: module.uri,
          handshakeTimeout: const Duration(seconds: 5),
        ),
        throwsA(isA<ExtensionRejected>()),
      );

      await module.parent.delete(recursive: true);
    });
  });

  group('IsolateExtensionTransport observation', () {
    test('an event frame surfaces on the events stream', () async {
      final module = await _writeModule(_echoModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(),
      );
      final loaded = await transport.spawn(
        uri: module.uri,
        handshakeTimeout: const Duration(seconds: 5),
      );

      final event = loaded.events.first.timeout(const Duration(seconds: 5));
      // Trigger the module to emit an observation frame, then reply.
      final call = loaded.call('emit', const {}, CancelToken());
      final received = await event;
      expect(received, isA<RunStarted>());
      await call;

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('a granted topic delivers a snapshot then live events to the extension', () async {
      // The owner granted `runs`; the manifest observes it. A pre-existing
      // snapshot event is replayed first, then a live event is piped as an
      // `event` frame the module echoes back. The collector is attached
      // immediately after spawn so the snapshot echo (an isolate round-trip
      // that lands after spawn returns) is not missed on the broadcast stream.
      final publisher = StatePublisher.withLimits(capacity: 64);
      publisher.publish(
        StateTopic.runs,
        RunStarted(at: DateTime.utc(2026), runId: 'snap', profile: 'test'),
      );
      final module = await _writeModule(_snapshotProbeModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(observes: const ['runs']),
        publisher: publisher,
        approvals: _GrantingApprovals(const {'runs'}),
      );
      final loaded = await transport.spawn(
        uri: module.uri,
        handshakeTimeout: const Duration(seconds: 5),
      );

      final List<AgentEvent> received = <AgentEvent>[];
      final Completer<void> twoEvents = Completer<void>();
      loaded.events.listen((AgentEvent event) {
        received.add(event);
        if (received.length >= 2 && !twoEvents.isCompleted) {
          twoEvents.complete();
        }
      });

      // A live event published after subscribe is piped through as well.
      publisher.publish(
        StateTopic.runs,
        RunStarted(at: DateTime.utc(2026), runId: 'live', profile: 'test'),
      );

      await twoEvents.future.timeout(const Duration(seconds: 5));

      expect(received, hasLength(2));
      expect(
        received.first,
        isA<RunStarted>().having((RunStarted e) => e.runId, 'runId', 'snap'),
      );
      expect(
        received[1],
        isA<RunStarted>().having((RunStarted e) => e.runId, 'runId', 'live'),
      );

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('an ungranted topic is not subscribed', () async {
      // The manifest observes `runs` and `approvals`, but the owner granted
      // only `runs`: no subscription to `approvals` is created, so no data
      // leaks for the ungranted topic.
      final publisher = StatePublisher.withLimits(capacity: 64);
      final module = await _writeModule(_echoModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(observes: const ['runs', 'approvals']),
        publisher: publisher,
        approvals: _GrantingApprovals(const {'runs'}),
      );
      final loaded = await transport.spawn(
        uri: module.uri,
        handshakeTimeout: const Duration(seconds: 5),
      );

      expect(publisher.subscriberCount(StateTopic.runs), 1);
      expect(publisher.subscriberCount(StateTopic.approvals), 0);

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('a slow consumer overflows the queue and triggers resync', () async {
      // A capacity of 1 makes overflow deterministic: pause the subscription,
      // publish two events, and the bounded queue fails with resync. The probe
      // module reports the forwarded `resync_required` frame back as an event.
      final publisher = StatePublisher.withLimits(capacity: 1);
      final module = await _writeModule(_resyncProbeModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(observes: const ['runs']),
        publisher: publisher,
        approvals: _GrantingApprovals(const {'runs'}),
      );
      final loaded = await transport.spawn(
        uri: module.uri,
        handshakeTimeout: const Duration(seconds: 5),
      ) as IsolateLoadedExtension;

      final reported = loaded.events.first.timeout(const Duration(seconds: 5));
      loaded.pauseObservations();
      publisher.publish(
        StateTopic.runs,
        RunStarted(at: DateTime.utc(2026), runId: 'r1', profile: 'test'),
      );
      publisher.publish(
        StateTopic.runs,
        RunStarted(at: DateTime.utc(2026), runId: 'r2', profile: 'test'),
      );
      // Resume so the queued resync error is delivered (mirrors the SSE test).
      loaded.resumeObservations();

      final event = await reported;
      expect(event, isA<RunStarted>());
      expect((event as RunStarted).runId, 'resync:runs');

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });
  });

  group('IsolateExtensionTransport config delivery', () {
    test(
      'a config frame after hello reaches register through ctx.config',
      () async {
        final module = await _writeModule(_configProbeModule);
        final transport = IsolateExtensionTransport(
          verifier: _AcceptingVerifier(),
        );
        final mcp = <String, Object?>{
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['echo'],
            },
          },
        };

        final loaded = await transport.spawn(
          uri: module.uri,
          handshakeTimeout: const Duration(seconds: 5),
          configBlocks: {'mcp': mcp},
        );

        // The tool registered in `register` returns the block it read via
        // `ctx.config('mcp')`, proving the frame arrived before registration.
        final output = await loaded.call('getConfig', const {}, CancelToken());
        expect(output, mcp);

        await loaded.kill();
        await module.parent.delete(recursive: true);
      },
    );

    test('no config frame leaves ctx.config returning null', () async {
      final module = await _writeModule(_configProbeModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(),
      );

      final loaded = await transport.spawn(
        uri: module.uri,
        handshakeTimeout: const Duration(seconds: 5),
      );

      final output = await loaded.call('getConfig', const {}, CancelToken());
      expect(output, isNull);

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });
  });

  group('IsolateExtensionTransport host channel', () {
    test("a host.request inside a run is served by that run's host", () async {
      final dir = await _tempDir('in_run');
      File('${dir.path}/a.txt').writeAsStringSync('hello');
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory(dir.path);
      loaded.attachHostGrant({'host.fs:${dir.path}'});

      final output = await _callInScope(
        loaded,
        _scope(root: dir.path, factory: factory),
        'read',
        {'path': '${dir.path}/a.txt'},
      );

      expect(output, {'ok': 'hello'});
      expect(factory.builds, hasLength(1));
      expect(factory.builds.single.id, 'test');
      expect(factory.builds.single.granted, {'host.fs:${dir.path}'});

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('a host.request outside any call answers forbidden', () async {
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory('/repo');
      loaded.attachHostGrant(const {'host.fs:/repo'});

      final output = await loaded.call('read', {
        'path': '/repo/a',
      }, CancelToken());

      expect(output, {'err': 'forbidden'});
      expect(factory.builds, isEmpty);

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('a host.request after the run ended answers forbidden', () async {
      final dir = await _tempDir('after_run');
      File('${dir.path}/a.txt').writeAsStringSync('hello');
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory(dir.path);
      loaded.attachHostGrant({'host.fs:${dir.path}'});

      final inside = await _callInScope(
        loaded,
        _scope(root: dir.path, factory: factory),
        'read',
        {'path': '${dir.path}/a.txt'},
      );
      expect(inside, {'ok': 'hello'});
      expect(factory.builds, hasLength(1));

      final after = await loaded.call('read', {'path': 'a.txt'}, CancelToken());
      expect(after, {'err': 'forbidden'});
      expect(factory.builds, hasLength(1));

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('no grant attached answers forbidden', () async {
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory('/repo');

      final output = await _callInScope(
        loaded,
        _scope(root: '/repo', factory: factory),
        'read',
        {'path': '/repo/a'},
      );

      expect(output, {'err': 'forbidden'});
      expect(factory.builds, isEmpty);

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test(
      'a loaded extension never receives the run\'s built-in workspace grant',
      () async {
        final module = await _writeModule(_hostCallModule);
        final loaded = await _spawnHost(module);
        final factory = _RecordingHostFactory('/repo');
        loaded.attachHostGrant(const <String>{});
        final scope = RunHostScope(
          runId: RunId('run-0'),
          root: '/repo',
          factory: factory,
          builtInExtensionId: 'workspace',
          builtInApproval: workspaceHostApproval(
            root: '/repo',
            shellAllowlist: const [
              ['echo'],
            ],
          ),
        );

        final output = await _callInScope(loaded, scope, 'read', {
          'path': '/repo/a.txt',
        });

        expect(output, {'err': 'forbidden'});
        expect(factory.builds, hasLength(1));
        expect(factory.builds.single.id, 'test');
        expect(factory.builds.single.granted, isEmpty);
        expect(
          factory.builds.map((build) => build.id),
          isNot(contains('workspace')),
        );

        await loaded.kill();
        await module.parent.delete(recursive: true);
      },
    );

    test('a host.request is not served across runs', () async {
      final a = await _tempDir('a');
      final b = await _tempDir('b');
      File('${a.path}/f.txt').writeAsStringSync('A');
      File('${b.path}/f.txt').writeAsStringSync('B');
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      loaded.attachHostGrant({'host.fs:${a.path}', 'host.fs:${b.path}'});
      final factoryA = _RecordingHostFactory(a.path);
      final factoryB = _RecordingHostFactory(b.path);

      final callA = _callInScope(
        loaded,
        _scope(root: a.path, factory: factoryA),
        'read',
        {'path': '${a.path}/f.txt'},
      );
      final callB = _callInScope(
        loaded,
        _scope(root: b.path, factory: factoryB),
        'read',
        {'path': '${b.path}/f.txt'},
      );
      final concurrent = await Future.wait([callA, callB]);
      // Two scopes are open with a call in flight: neither is attributable.
      expect(concurrent, [
        {'err': 'forbidden'},
        {'err': 'forbidden'},
      ]);
      expect(factoryA.builds, isEmpty);
      expect(factoryB.builds, isEmpty);

      final after = await loaded.call('read', {'path': 'f.txt'}, CancelToken());
      expect(after, {'err': 'forbidden'});

      final single = await _callInScope(
        loaded,
        _scope(root: b.path, factory: factoryB),
        'read',
        {'path': '${b.path}/f.txt'},
      );
      expect(single, {'ok': 'B'});
      expect(factoryB.builds, hasLength(1));
      expect(factoryB.builds.single.granted, {
        'host.fs:${a.path}',
        'host.fs:${b.path}',
      });

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('two loaded extensions each reach their own host', () async {
      final a = await _tempDir('alpha');
      final b = await _tempDir('beta');
      File('${a.path}/f.txt').writeAsStringSync('A');
      File('${b.path}/f.txt').writeAsStringSync('B');
      final module = await _writeModule(_hostCallModule);
      final alpha = await _spawnHost(module, id: 'alpha');
      final beta = await _spawnHost(module, id: 'beta');
      alpha.attachHostGrant({'host.fs:${a.path}'});
      beta.attachHostGrant(const <String>{});
      final factoryA = _RecordingHostFactory(a.path);
      final factoryB = _RecordingHostFactory(b.path);

      final alphaResult = await _callInScope(
        alpha,
        _scope(root: a.path, factory: factoryA),
        'read',
        {'path': '${a.path}/f.txt'},
      );
      final betaResult = await _callInScope(
        beta,
        _scope(root: b.path, factory: factoryB),
        'read',
        {'path': '${b.path}/f.txt'},
      );

      expect(alphaResult, {'ok': 'A'});
      expect(betaResult, {'err': 'forbidden'});
      expect(factoryA.builds.single.id, 'alpha');
      expect(factoryA.builds.single.granted, {'host.fs:${a.path}'});
      expect(factoryB.builds.single.id, 'beta');
      expect(factoryB.builds.single.granted, isEmpty);

      await alpha.kill();
      await beta.kill();
      await module.parent.delete(recursive: true);
    });

    test('a resumed run (same run id, new scope) rebuilds the host and closes '
        'the old one', () async {
      final dir = await _tempDir('resume');
      File('${dir.path}/a.txt').writeAsStringSync('hello');
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory(dir.path);
      loaded.attachHostGrant({'host.fs:${dir.path}'});

      final first = await _callInScope(
        loaded,
        _scope(root: dir.path, factory: factory),
        'read',
        {'path': '${dir.path}/a.txt'},
      );
      final second = await _callInScope(
        loaded,
        _scope(root: dir.path, factory: factory),
        'read',
        {'path': '${dir.path}/a.txt'},
      );

      expect(first, {'ok': 'hello'});
      expect(second, {'ok': 'hello'});
      expect(factory.builds, hasLength(2));
      expect(factory.probes[0].closeAllCount, 1);
      expect(factory.probes[1].closeAllCount, 0);

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test(
      'a chat run (no root) serves the static grant with no filesystem root',
      () async {
        final module = await _writeModule(_hostCallModule);
        final loaded = await _spawnHost(module);
        final factory = _RecordingHostFactory(null);
        loaded.attachHostGrant(const {'host.fs:/etc'});

        final output = await _callInScope(
          loaded,
          _scope(factory: factory),
          'read',
          {'path': '/etc/x'},
        );

        expect(output, {'err': 'invalid_path'});
        expect(factory.builds.single.id, 'test');
        expect(factory.builds.single.granted, {'host.fs:/etc'});

        await loaded.kill();
        await module.parent.delete(recursive: true);
      },
    );

    test('a denied filesystem path is answered forbidden', () async {
      final dir = await _tempDir('denied');
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory(dir.path);
      loaded.attachHostGrant({'host.fs:${dir.path}'});

      final output = await _callInScope(
        loaded,
        _scope(root: dir.path, factory: factory),
        'read',
        {'path': '/elsewhere/x'},
      );

      expect(output, {'err': 'forbidden'});

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('an unknown op is answered invalid_request', () async {
      final dir = await _tempDir('unknown_op');
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory(dir.path);
      loaded.attachHostGrant({'host.fs:${dir.path}'});

      final output = await _callInScope(
        loaded,
        _scope(root: dir.path, factory: factory),
        'bogus',
      );

      expect(output, {'err': 'invalid_request'});

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });

    test('a path escape is answered invalid_path', () async {
      final module = await _writeModule(_hostCallModule);
      final loaded = await _spawnHost(module);
      final factory = _RecordingHostFactory('/repo');
      loaded.attachHostGrant(const {'host.fs:/repo'});

      final output = await _callInScope(
        loaded,
        _scope(root: '/repo', factory: factory),
        'read',
        {'path': '/repo/../etc/passwd'},
      );

      expect(output, {'err': 'invalid_path'});

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });
  });

  group('IsolateExtensionTransport pre-spawn verification', () {
    test('an invalid sidecar never spawns the module', () async {
      final dir = await Directory.systemTemp.createTemp('m5_iso_preverify');
      final marker = File('${dir.path}/spawned.marker');
      final module = File('${dir.path}/module.dart')
        ..writeAsStringSync(_markerModule.replaceAll('%MARKER%', marker.path));
      final transport = IsolateExtensionTransport(
        // The real verifier reads the sidecar `module.dart.json`, which is
        // absent here, so `verify` rejects before the spawn.
        verifier: SignedManifestVerifier(
          verifier: ExtensionVerifier(
            anchor: const TrustAnchor(keys: <TrustedKey>[]),
          ),
        ),
      );

      await expectLater(
        transport.spawn(
          uri: module.uri,
          // Enough time for a spawn + main to write the marker if the module
          // were spawned; the pre-spawn check rejects immediately.
          handshakeTimeout: const Duration(milliseconds: 200),
        ),
        throwsA(isA<ExtensionRejected>()),
      );

      expect(
        marker.existsSync(),
        isFalse,
        reason: 'the module must be rejected before Isolate.spawnUri runs main',
      );
      await dir.delete(recursive: true);
    });

    test('a verified module still spawns and serves', () async {
      final module = await _writeModule(_echoModule);
      final transport = IsolateExtensionTransport(
        verifier: _AcceptingVerifier(),
      );

      final loaded = await transport.spawn(
        uri: module.uri,
        handshakeTimeout: const Duration(seconds: 5),
      );

      expect(loaded.manifest.id, 'test');
      expect(await loaded.call('echo', {'x': 2}, CancelToken()), {
        'tool': 'echo',
        'input': {'x': 2},
      });

      await loaded.kill();
      await module.parent.delete(recursive: true);
    });
  });
}

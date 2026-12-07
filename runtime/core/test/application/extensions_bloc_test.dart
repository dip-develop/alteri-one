// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:test/test.dart';

import 'extension_fakes.dart';

ExtensionManifest _manifest(String id, {List<String> tools = const []}) =>
    ExtensionManifest(
      id: id,
      version: '1.0.0',
      contract: '2.0.0',
      sdk: '3.14.0',
      target: 'linux-x64',
      provides: ExtensionProvides(
        tools: tools,
        triggers: const [],
        channels: const [],
        context: const [],
        memoryBackend: false,
        skills: const [],
      ),
      permissions: const [],
      sha256: 'abc123',
      signature: 'deadbeef',
    );

FakeLoadedExtension _loaded(
  String id, {
  List<String> tools = const [],
  Stream<AgentEvent>? events,
}) => FakeLoadedExtension(
  manifest: _manifest(id, tools: tools),
  events: events ?? const Stream.empty(),
);

const _weatherUri = 'file:///ext/weather.aot';

StreamController<AgentEvent>? crashController;

/// Holds an overlapping load's spawn until the test releases it.
Completer<void>? gate;

/// The transport the overlapping-load test inspects after `act`.
FakeExtensionTransport? loadingTransport;

/// The loaded count captured before `blocTest` closes the bloc.
int? loadedCountAfterAct;

void main() {
  setUp(applyBlocDefaults);

  Set<String>? granted;
  Set<String>? observes;
  FakeLoadedExtension? grantTarget;
  var published = <AgentEvent>[];

  group('ExtensionsBloc load', () {
    blocTest<ExtensionsBloc, ExtensionsState>(
      'registers a spawned extension',
      build: () {
        final loaded = _loaded('weather');
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      },
      verify: (bloc) {
        expect(bloc.state.registry, {'weather': ExtensionLifecycle.loaded});
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'exposes the effective approval from the reader',
      build: () {
        final loaded = _loaded('weather');
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
          approvals: _FakeApprovalReader(
            EffectiveApproval(
              EffectivePermissions(const {'host.memory.read'}),
              const {'runs'},
              const {},
            ),
          ),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
        granted = bloc.approvalFor('weather')?.permissions.granted;
        observes = bloc.approvalFor('weather')?.observes;
      },
      verify: (_) {
        expect(granted, {'host.memory.read'});
        expect(observes, {'runs'});
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'defaults to a deny when no reader is configured',
      build: () => ExtensionsBloc(
        transport: FakeExtensionTransport(loaded: _loaded('weather')),
      ),
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
        granted = bloc.approvalFor('weather')?.permissions.granted;
      },
      verify: (_) {
        expect(granted, isEmpty);
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'a registered extension is attached its owner-approved permission set',
      build: () {
        grantTarget = _loaded('weather');
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: grantTarget!),
          approvals: _FakeApprovalReader(
            EffectiveApproval(
              EffectivePermissions(const {'host.memory.read'}),
              const {'runs'},
              const {},
            ),
          ),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
      },
      verify: (_) {
        expect(grantTarget!.attachHostGrantCalls, 1);
        expect(grantTarget!.attachedHostGrant, {'host.memory.read'});
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'a rejected load is never attached a grant',
      build: () {
        // The manifest id does not match the requested `weather`, so `_register`
        // is never reached.
        grantTarget = _loaded('other');
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: grantTarget!),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      },
      verify: (bloc) {
        expect(bloc.state.registry['weather'], ExtensionLifecycle.crashed);
        expect(grantTarget!.attachHostGrantCalls, 0);
        expect(grantTarget!.attachedHostGrant, isNull);
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'marks crashed when spawn throws',
      build: () => ExtensionsBloc(
        transport: FakeExtensionTransport(
          error: const ExtensionRejected('bad-signature'),
        ),
      ),
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      },
      verify: (bloc) {
        expect(bloc.state.registry, {'weather': ExtensionLifecycle.crashed});
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'rejects a manifest id mismatch',
      build: () => ExtensionsBloc(
        transport: FakeExtensionTransport(loaded: _loaded('other')),
      ),
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      },
      verify: (bloc) {
        expect(bloc.state.registry, {'weather': ExtensionLifecycle.crashed});
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'rejects a duplicate tool name',
      build: () {
        final a = _loaded('a', tools: const ['x']);
        final b = _loaded('b', tools: const ['x']);
        return ExtensionsBloc(
          transport: FakeExtensionTransport(
            byUri: {
              Uri.parse('file:///ext/a.aot'): a,
              Uri.parse('file:///ext/b.aot'): b,
            },
          ),
        );
      },
      act: (bloc) async {
        bloc
          ..add(
            ExtensionLoadRequestedEvent(
              extensionId: 'a',
              uri: Uri.parse('file:///ext/a.aot'),
            ),
          )
          ..add(
            ExtensionLoadRequestedEvent(
              extensionId: 'b',
              uri: Uri.parse('file:///ext/b.aot'),
            ),
          );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      },
      verify: (bloc) {
        expect(bloc.state.registry['a'], ExtensionLifecycle.loaded);
        expect(bloc.state.registry['b'], ExtensionLifecycle.crashed);
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'spawns once when two loads of one id overlap',
      build: () {
        gate = Completer<void>();
        final transport = FakeExtensionTransport(
          loaded: _loaded('weather'),
          gate: () => gate!.future,
        );
        loadingTransport = transport;
        return ExtensionsBloc(transport: transport);
      },
      act: (bloc) async {
        final uri = Uri.parse(_weatherUri);
        // Both events are queued before the first spawn completes, the way two
        // concurrent `:load` requests reach the bloc for a stopped id.
        bloc
          ..add(ExtensionLoadRequestedEvent(extensionId: 'weather', uri: uri))
          ..add(ExtensionLoadRequestedEvent(extensionId: 'weather', uri: uri));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        gate!.complete();
        await _waitLoaded(bloc, 'weather');
        loadedCountAfterAct = bloc.loaded.length;
      },
      verify: (bloc) {
        // The second event was dropped: one spawn, one registration, so the
        // first isolate is not orphaned by a second overwrite.
        expect(loadingTransport!.spawnCalls, hasLength(1));
        expect(loadedCountAfterAct, 1);
        expect(bloc.state.registry['weather'], ExtensionLifecycle.loaded);
      },
    );
  });

  group('ExtensionsBloc config blocks (M8 Step 4)', () {
    FakeExtensionTransport? captured;

    blocTest<ExtensionsBloc, ExtensionsState>(
      'passes useConfigBlocks to the transport on spawn',
      build: () {
        final transport = FakeExtensionTransport(loaded: _loaded('weather'));
        captured = transport;
        final bloc = ExtensionsBloc(transport: transport);
        bloc.useConfigBlocks(<String, Object?>{
          'mcp': <String, Object?>{'servers': <String, Object?>{}},
        });
        return bloc;
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
      },
      verify: (_) {
        expect(captured!.spawnConfigBlocks, <Map<String, Object?>>[
          <String, Object?>{
            'mcp': <String, Object?>{'servers': <String, Object?>{}},
          },
        ]);
      },
    );
  });

  group('ExtensionsBloc unload', () {
    blocTest<ExtensionsBloc, ExtensionsState>(
      'drains then stops a loaded extension',
      build: () {
        final loaded = _loaded('weather');
        final bloc = ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
        );
        addTearDown(() => expect(loaded.drainCount, 1));
        return bloc;
      },
      act: (bloc) async {
        bloc
          ..add(
            ExtensionLoadRequestedEvent(
              extensionId: 'weather',
              uri: Uri.parse(_weatherUri),
            ),
          )
          ..add(const ExtensionUnloadRequestedEvent('weather'));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      },
      verify: (bloc) {
        expect(bloc.state.registry, {'weather': ExtensionLifecycle.stopped});
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'ignores an unknown id',
      build: () => ExtensionsBloc(
        transport: FakeExtensionTransport(loaded: _loaded('weather')),
      ),
      act: (bloc) => bloc.add(const ExtensionUnloadRequestedEvent('unknown')),
      expect: () => <ExtensionsState>[],
    );
  });

  group('ExtensionsBloc crash', () {
    blocTest<ExtensionsBloc, ExtensionsState>(
      'marks crashed when the extension reports a crash',
      build: () {
        final controller = StreamController<AgentEvent>.broadcast();
        crashController = controller;
        final loaded = _loaded('weather', events: controller.stream);
        addTearDown(controller.close);
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        crashController!.add(
          ExtensionStateChanged(
            at: DateTime.utc(2026),
            extensionId: 'weather',
            state: 'crashed',
          ),
        );
      },
      wait: const Duration(milliseconds: 10),
      verify: (bloc) {
        expect(bloc.state.registry, {'weather': ExtensionLifecycle.crashed});
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'restarts after a crash then stops after the crash limit',
      build: () {
        final controller = StreamController<AgentEvent>.broadcast();
        crashController = controller;
        addTearDown(controller.close);
        // Each spawn returns a fresh extension wired to the same controller, so
        // every restart can crash again until the limit is reached.
        final transport = FakeExtensionTransport(
          loaded: _loaded('weather', events: controller.stream),
        );
        return ExtensionsBloc(
          transport: transport,
          maxConsecutiveCrashes: 2,
          restartBackoff: const Duration(milliseconds: 5),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        crashController!.add(_crash('weather'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        crashController!.add(_crash('weather'));
      },
      wait: const Duration(milliseconds: 60),
      verify: (bloc) {
        // Initial load plus one restart before the limit is hit.
        expect(bloc.state.registry, {'weather': ExtensionLifecycle.stopped});
      },
    );
  });

  group('ExtensionsBloc tool-risk admission (#175)', () {
    FakeLoadedExtension? admitted;
    FakeLoadedExtension? rejected;
    int? killCountAfterAct;
    _AdmissionProbe? probe;
    FakeExtensionTransport? transportUsed;

    blocTest<ExtensionsBloc, ExtensionsState>(
      'rejects a load whose profile rule lowers a declared tool risk',
      build: () {
        final loaded = _loaded('weather', tools: const ['forecast']);
        rejected = loaded;
        final transport = FakeExtensionTransport(loaded: loaded);
        transportUsed = transport;
        final publisher = StatePublisher.withLimits(capacity: 64);
        published = <AgentEvent>[];
        final subscription = publisher
            .subscribe(StateTopic.extensions)
            .listen(published.add);
        addTearDown(subscription.cancel);
        return ExtensionsBloc(
          transport: transport,
          publisher: publisher,
          profileReader: () =>
              _profile(toolRisks: const {'weather.forecast': Risk.read}),
          // A short backoff so "past the backoff" is a short wait.
          restartBackoff: const Duration(milliseconds: 20),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _settle(
          () => bloc.state.registry['weather'] == ExtensionLifecycle.crashed,
        );
        // Past the restart backoff: a rejected load that had started a restart
        // loop would have spawned again by now.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        probe = _probe(bloc);
        killCountAfterAct = rejected!.killCount;
      },
      verify: (bloc) {
        expect(bloc.state.registry['weather'], ExtensionLifecycle.crashed);
        expect(probe!.loadedCount, 0);
        expect(probe!.extensionMissing, isTrue);
        expect(probe!.approvalMissing, isTrue);
        expect(probe!.specCount, 0);
        expect(killCountAfterAct, 1);
        // The check ran before `_register`: no host grant was attached.
        expect(rejected!.attachHostGrantCalls, 0);
        expect(rejected!.attachedHostGrant, isNull);
        // No restart loop: the rejected module was spawned exactly once.
        expect(transportUsed!.spawnCalls, hasLength(1));
        expect(
          published.where(
            (event) =>
                event is ExtensionStateChanged && event.state == 'loaded',
          ),
          isEmpty,
        );
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'admits an equal risk rule',
      build: () {
        final loaded = _loaded('weather', tools: const ['forecast']);
        admitted = loaded;
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
          profileReader: () =>
              _profile(toolRisks: const {'weather.forecast': Risk.external}),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
        probe = _probe(bloc);
        killCountAfterAct = admitted!.killCount;
      },
      verify: (bloc) {
        expect(bloc.state.registry['weather'], ExtensionLifecycle.loaded);
        expect(probe!.loadedCount, 1);
        expect(killCountAfterAct, 0);
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'admits a raised risk rule',
      build: () {
        final loaded = _loaded('weather', tools: const ['forecast']);
        admitted = loaded;
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
          profileReader: () =>
              _profile(toolRisks: const {'weather.forecast': Risk.destructive}),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
        probe = _probe(bloc);
        killCountAfterAct = admitted!.killCount;
      },
      verify: (bloc) {
        expect(bloc.state.registry['weather'], ExtensionLifecycle.loaded);
        expect(probe!.loadedCount, 1);
        expect(killCountAfterAct, 0);
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'admits a rule naming a tool the extension does not provide',
      build: () {
        final loaded = _loaded('weather', tools: const ['forecast']);
        admitted = loaded;
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
          profileReader: () =>
              _profile(toolRisks: const {'other.x': Risk.read}),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
        probe = _probe(bloc);
        killCountAfterAct = admitted!.killCount;
      },
      verify: (bloc) {
        expect(bloc.state.registry['weather'], ExtensionLifecycle.loaded);
        expect(probe!.loadedCount, 1);
        expect(killCountAfterAct, 0);
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'admits the load when no profile is installed',
      build: () {
        final loaded = _loaded('weather', tools: const ['forecast']);
        admitted = loaded;
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
          profileReader: () => null,
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
        probe = _probe(bloc);
        killCountAfterAct = admitted!.killCount;
      },
      verify: (bloc) {
        expect(bloc.state.registry['weather'], ExtensionLifecycle.loaded);
        expect(probe!.loadedCount, 1);
        expect(killCountAfterAct, 0);
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      're-checks the profile on crash-restart and rejects a lowering restart',
      build: () {
        final controller = StreamController<AgentEvent>.broadcast();
        crashController = controller;
        addTearDown(controller.close);
        final loaded = _loaded(
          'weather',
          tools: const ['forecast'],
          events: controller.stream,
        );
        admitted = loaded;
        var reads = 0;
        return ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
          approvals: _FakeApprovalReader(
            EffectiveApproval(
              EffectivePermissions(const {'host.memory.read'}),
              const {},
              const {},
            ),
          ),
          profileReader: () {
            reads++;
            // The first load is admitted; the restart sees a lowering rule.
            return reads == 1
                ? _profile()
                : _profile(toolRisks: const {'weather.forecast': Risk.read});
          },
          maxConsecutiveCrashes: 2,
          restartBackoff: const Duration(milliseconds: 5),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await _waitLoaded(bloc, 'weather');
        crashController!.add(_crash('weather'));
        await _settle(
          () => bloc.state.registry['weather'] == ExtensionLifecycle.stopped,
        );
        probe = _probe(bloc);
        killCountAfterAct = admitted!.killCount;
      },
      verify: (bloc) {
        expect(bloc.state.registry['weather'], ExtensionLifecycle.stopped);
        expect(probe!.loadedCount, 0);
        // Killed once on the crash, again when the restart is rejected.
        expect(killCountAfterAct, 2);
        // The admitted load attached its grant once; the rejected restart
        // attached nothing.
        expect(admitted!.attachHostGrantCalls, 1);
        expect(admitted!.attachedHostGrant, {'host.memory.read'});
      },
    );
  });

  group('ExtensionsBloc publisher (M8 Step 10)', () {
    blocTest<ExtensionsBloc, ExtensionsState>(
      'removes a crashed extension and publishes an extensions event',
      build: () {
        final controller = StreamController<AgentEvent>.broadcast();
        crashController = controller;
        addTearDown(controller.close);
        final publisher = StatePublisher.withLimits(capacity: 64);
        published = <AgentEvent>[];
        final subscription = publisher
            .subscribe(StateTopic.extensions)
            .listen(published.add);
        addTearDown(subscription.cancel);
        // Each spawn returns a fresh extension wired to the same controller, so
        // every restart can crash again until the limit is reached.
        return ExtensionsBloc(
          transport: FakeExtensionTransport(
            loaded: _loaded('weather', events: controller.stream),
          ),
          publisher: publisher,
          maxConsecutiveCrashes: 2,
          restartBackoff: const Duration(milliseconds: 5),
        );
      },
      act: (bloc) async {
        bloc.add(
          ExtensionLoadRequestedEvent(
            extensionId: 'weather',
            uri: Uri.parse(_weatherUri),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        crashController!.add(_crash('weather'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        crashController!.add(_crash('weather'));
      },
      wait: const Duration(milliseconds: 60),
      verify: (bloc) {
        // The extension (and its tools) is gone from the registry.
        expect(bloc.loaded, isEmpty);
        expect(bloc.state.registry['weather'], ExtensionLifecycle.stopped);
        // A lifecycle event reached the extensions topic.
        expect(
          published,
          contains(
            isA<ExtensionStateChanged>().having(
              (e) => e.state,
              'state',
              'stopped',
            ),
          ),
        );
      },
    );
  });
}

AgentEvent _crash(String id) => ExtensionStateChanged(
  at: DateTime.utc(2026),
  extensionId: id,
  state: 'crashed',
);

/// Captures the live bloc state before `blocTest` closes it, since `verify`
/// runs after `close()` has drained `_loaded`.
final class _AdmissionProbe {
  const new({
    required this.loadedCount,
    required this.extensionMissing,
    required this.approvalMissing,
    required this.specCount,
  });

  final int loadedCount;
  final bool extensionMissing;
  final bool approvalMissing;
  final int specCount;
}

_AdmissionProbe _probe(ExtensionsBloc bloc) => _AdmissionProbe(
  loadedCount: bloc.loaded.length,
  extensionMissing: bloc.extension('weather') == null,
  approvalMissing: bloc.approvalFor('weather') == null,
  specCount: ExtensionToolRegistry(bloc).snapshot('assistant').specs.length,
);

Profile _profile({Map<String, Risk> toolRisks = const {}}) => Profile(
  'assistant',
  'local',
  'chat',
  const [],
  Budget.standard(),
  const {},
  toolRisks,
);

/// An [ApprovalReader] returning a fixed [EffectiveApproval].
final class _FakeApprovalReader implements ApprovalReader {
  new(this._approval);

  final EffectiveApproval _approval;

  @override
  EffectiveApproval read(ExtensionManifest manifest) => _approval;
}

/// Waits until [id] reaches [ExtensionLifecycle.loaded] in [bloc], or times out.
Future<void> _waitLoaded(ExtensionsBloc bloc, String id) async {
  for (var i = 0; i < 100; i++) {
    if (bloc.state.registry[id] == ExtensionLifecycle.loaded) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('$id did not reach loaded');
}

/// Polls [done] until it holds, or fails after a short timeout.
Future<void> _settle(bool Function() done) async {
  for (var i = 0; i < 200; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('ExtensionsBloc did not settle');
}

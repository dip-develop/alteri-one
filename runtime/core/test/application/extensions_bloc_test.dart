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

void main() {
  setUp(applyBlocDefaults);

  Set<String>? granted;
  Set<String>? observes;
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
  });

  group('ExtensionsBloc load risk validation (section 14.3)', () {
    String? rejection;

    Profile profile(Map<String, Risk> toolRisks) => Profile(
      'assistant',
      'local',
      'assistant',
      const [],
      Budget.standard(),
      const {},
      toolRisks,
    );

    /// Installs a validator that derives the declared risks from the bloc's
    /// loaded tools, the same source the daemon reads.
    void validateAgainst(ExtensionsBloc bloc, Profile assistant) {
      bloc.useLoadValidator((_) {
        final declared = <String, Risk>{
          for (final spec in ExtensionToolRegistry(
            bloc,
          ).snapshot('assistant').specs)
            spec.name: spec.risk,
        };
        assistant.validateToolRisks(declared);
      });
    }

    setUp(() => rejection = null);

    blocTest<ExtensionsBloc, ExtensionsState>(
      'rejects a load whose tool risk the profile would lower',
      build: () {
        final loaded = _loaded('weather', tools: const ['wipe']);
        final bloc = ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
        );
        // An extension tool declares `external`; the profile lowers it to
        // `read`, which the load must reject.
        validateAgainst(bloc, profile({'weather.wipe': Risk.read}));
        addTearDown(() {
          expect(loaded.killCount, 1);
        });
        return bloc;
      },
      act: (bloc) async {
        rejection = await bloc.load('weather', Uri.parse(_weatherUri));
      },
      verify: (bloc) {
        expect(rejection, contains('lower than its declared risk'));
        expect(bloc.state.registry['weather'], ExtensionLifecycle.crashed);
        // No partially-loaded extension: the registry and the served tools are
        // exactly as before the attempt.
        expect(bloc.loaded, isEmpty);
        expect(
          ExtensionToolRegistry(bloc).snapshot('assistant').specs,
          isEmpty,
        );
      },
    );

    blocTest<ExtensionsBloc, ExtensionsState>(
      'admits a load whose configured risk is not lower',
      build: () {
        final loaded = _loaded('weather', tools: const ['wipe']);
        final bloc = ExtensionsBloc(
          transport: FakeExtensionTransport(loaded: loaded),
        );
        validateAgainst(bloc, profile({'weather.wipe': Risk.destructive}));
        return bloc;
      },
      act: (bloc) async {
        rejection = await bloc.load('weather', Uri.parse(_weatherUri));
      },
      verify: (bloc) {
        expect(rejection, isNull);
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

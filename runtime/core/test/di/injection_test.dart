// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import '../application/agent_fakes.dart';
import '../application/extension_fakes.dart';

void main() {
  Directory? tempDir;

  tearDown(() async {
    // The container owns the journal only as a value; closing is the caller's
    // job (see `registerJournal`), so do it before the boxes' directory goes.
    if (getIt.isRegistered<HiveJournal>()) {
      await getIt<HiveJournal>().close();
    }
    await getIt.reset();
    final dir = tempDir;
    tempDir = null;
    if (dir != null) {
      await dir.delete(recursive: true);
    }
  });

  test('configureCore registers the state components', () {
    configureCore(environment: 'test');

    expect(getIt<ApprovalsBloc>(), isA<ApprovalsBloc>());
    expect(getIt<ExtensionsBloc>(), isA<ExtensionsBloc>());
    expect(getIt<SchedulerBloc>(), isA<SchedulerBloc>());
    expect(getIt<TriggersCubit>(), isA<TriggersCubit>());
    expect(getIt<ChannelsCubit>(), isA<ChannelsCubit>());
    expect(getIt<StatePublisher>(), isA<StatePublisher>());
    // Registered, but not resolved here: RunService depends on AgentDepsFactory,
    // which depends on LlmPort, and providers land in M3.
    expect(getIt.isRegistered<RunService>(), isTrue);
  });

  test('the default PolicyGate is fail-closed', () {
    configureCore(environment: 'test');

    final gate = getIt<PolicyGate>();
    final decision = gate.decide(
      tool: 'weather__forecast',
      risk: Risk.read,
      taints: {},
      caps: RunCapabilities(
        {'weather__forecast'},
        {},
        const [],
        MemoryRights.read,
      ),
    );
    // No profile rules are configured yet: every call is denied.
    expect(decision, Decision.deny);
  });

  test('blocs are singletons within one environment', () {
    configureCore(environment: 'test');

    expect(identical(getIt<ApprovalsBloc>(), getIt<ApprovalsBloc>()), isTrue);
  });

  group('fail-closed agent defaults', () {
    test('AgentConfig keeps the declared risk', () {
      configureCore(environment: 'test');

      expect(getIt<AgentConfig>().riskFor('weather__forecast'), isNull);
    });

    test('ApprovalService refuses every request', () async {
      configureCore(environment: 'test');

      final approved = await getIt<ApprovalService>().ask(
        fakeRun(),
        fakeSpec('weather__forecast'),
        const {},
      );
      expect(approved, isFalse);
    });

    test('ToolRegistry has only the built-in skill.load', () {
      configureCore(environment: 'test');

      // Extensions land in M5; with none loaded the only tool is the built-in
      // `skill.load`, which refuses while no skill is approved (Step 15).
      final specs = getIt<ToolRegistry>().snapshot('test').specs;
      expect(specs.map((spec) => spec.llmName), ['skill_load']);
    });

    test('ContextBuilder starts from the prompt alone', () async {
      configureCore(environment: 'test');
      final run = fakeRun();

      final messages = await getIt<ContextBuilder>().build(run);
      expect(messages, hasLength(1));
      expect(messages.single.role, MessageRole.user);
      expect(messages.single.text, contains(run.prompt));
    });
  });

  group('registerProviders', () {
    test('registers every provider and looks them up by kind', () {
      configureCore(environment: 'test');
      final provider = _FakeProvider('fake');

      registerProviders([provider]);

      expect(getIt<ProviderRegistry>().isRegistered('fake'), isTrue);
      expect(getIt<ProviderRegistry>()['fake'], same(provider));
    });

    test('rejects a duplicate kind without storing any provider', () {
      configureCore(environment: 'test');
      final first = _FakeProvider('fake');
      final second = _FakeProvider('fake');
      final other = _FakeProvider('other');

      expect(() => registerProviders([first, second, other]), throwsStateError);
      // All-or-nothing: even the non-duplicate provider is not stored.
      expect(getIt<ProviderRegistry>().isRegistered('fake'), isFalse);
      expect(getIt<ProviderRegistry>().isRegistered('other'), isFalse);
    });

    test('rejects a kind that is already registered', () {
      configureCore(environment: 'test');
      registerProviders([_FakeProvider('fake')]);

      expect(
        () => registerProviders([_FakeProvider('fake')]),
        throwsStateError,
      );
    });

    test('rejects an empty kind without storing any provider', () {
      configureCore(environment: 'test');
      final other = _FakeProvider('other');

      expect(
        () => registerProviders([_FakeProvider(''), other]),
        throwsStateError,
      );
      // All-or-nothing: the non-empty provider is not stored either.
      expect(getIt<ProviderRegistry>().isRegistered(''), isFalse);
      expect(getIt<ProviderRegistry>().isRegistered('other'), isFalse);
    });

    test('operator [] throws a StateError for an unknown kind', () {
      configureCore(environment: 'test');
      registerProviders([_FakeProvider('fake')]);

      expect(() => getIt<ProviderRegistry>()['missing'], throwsStateError);
    });

    test('an empty registration is a no-op', () {
      configureCore(environment: 'test');

      registerProviders(const []);

      expect(getIt<ProviderRegistry>().kinds, isEmpty);
    });
  });

  group('registerLlmPort', () {
    test('binds the port and RunService resolves after it', () async {
      configureCore(environment: 'test');
      tempDir = Directory.systemTemp.createTempSync('injection_llm_');
      await registerJournal(directory: tempDir!.path);

      final llm = FakeLlm(
        (call, messages) => Turn('done', Message.assistant('done'), const []),
      );
      registerLlmPort(llm);

      expect(identical(getIt<LlmPort>(), llm), isTrue);
      // RunService depends on AgentDepsFactory, which depends on LlmPort; once
      // the port is bound the whole chain resolves.
      expect(getIt<RunService>(), isA<RunService>());
    });

    test('a second call throws a StateError', () {
      configureCore(environment: 'test');
      registerLlmPort(
        FakeLlm(
          (call, messages) => Turn('done', Message.assistant('done'), const []),
        ),
      );

      expect(
        () => registerLlmPort(
          FakeLlm(
            (call, messages) =>
                Turn('again', Message.assistant('again'), const []),
          ),
        ),
        throwsStateError,
      );
    });
  });

  group('registerJournal', () {
    test('registers a HiveJournal as the JournalPort', () async {
      configureCore(environment: 'test');
      tempDir = await Directory.systemTemp.createTemp('injection_journal_');

      await registerJournal(directory: tempDir!.path);

      expect(getIt<HiveJournal>(), isA<HiveJournal>());
      expect(identical(getIt<JournalPort>(), getIt<HiveJournal>()), isTrue);

      // A started/finished round-trip through the container.
      final run = RunId('run-a');
      final seq = await getIt<JournalPort>().started(run, 'tool', Risk.read);
      await getIt<JournalPort>().finished(
        run,
        seq,
        InvocationStatus.succeeded,
        null,
      );
      final invocations = await getIt<JournalPort>().forRun(run);
      expect(invocations, hasLength(1));
      expect(invocations.single.status, InvocationStatus.succeeded);
    });

    test('throws when a JournalPort is already registered', () async {
      configureCore(environment: 'test');
      tempDir = await Directory.systemTemp.createTemp('injection_journal_');
      await registerJournal(directory: tempDir!.path);

      await expectLater(
        registerJournal(directory: tempDir!.path),
        throwsA(isA<StateError>()),
      );
    });

    test('throws when only a HiveJournal is already registered', () async {
      configureCore(environment: 'test');
      tempDir = await Directory.systemTemp.createTemp('injection_journal_');
      final existing = await HiveJournal.open(tempDir!.path);
      getIt.registerSingleton<HiveJournal>(existing);

      // Both registrations are checked before any box is opened, so this does
      // not try to open a second set of boxes on the same directory.
      await expectLater(
        registerJournal(directory: tempDir!.path),
        throwsA(isA<StateError>()),
      );
      expect(getIt.isRegistered<JournalPort>(), isFalse);
      expect(identical(getIt<HiveJournal>(), existing), isTrue);
    });
  });

  group('AgentDepsFactory', () {
    test('resolves from the container and decorates the provider', () {
      configureCore(environment: 'test');
      final llm = FakeLlm(
        (call, messages) => Turn('done', Message.assistant('done'), const []),
      );
      final journal = FakeJournal();
      getIt
        ..registerSingleton<LlmPort>(llm)
        ..registerSingleton<JournalPort>(journal);

      final deps = getIt<AgentDepsFactory>().forRun(RunId('run-a'));

      // The production path never hands out the bare provider.
      expect(deps.llm, isA<RedactingLlm>());
      expect(identical(deps.llm, llm), isFalse);
      expect(identical(deps.journal, journal), isTrue);
      expect(identical(deps.registry, getIt<ToolRegistry>()), isTrue);
      expect(identical(deps.policy, getIt<PolicyGate>()), isTrue);
      expect(identical(deps.approvals, getIt<ApprovalService>()), isTrue);
      expect(identical(deps.config, getIt<AgentConfig>()), isTrue);
      expect(identical(deps.context, getIt<ContextBuilder>()), isTrue);
    });

    test('decorates per run and journals under the run id', () async {
      configureCore(environment: 'test');
      tempDir = await Directory.systemTemp.createTemp('injection_deps_');
      await registerJournal(directory: tempDir!.path);
      getIt.registerSingleton<LlmPort>(
        FakeLlm(
          (call, messages) => Turn('done', Message.assistant('done'), const []),
        ),
      );

      final factory = getIt<AgentDepsFactory>();
      final first = factory.forRun(RunId('run-a'));
      final second = factory.forRun(RunId('run-b'));

      // Separate decorators, one shared journal.
      expect(identical(first.llm, second.llm), isFalse);
      expect(identical(first.journal, second.journal), isTrue);

      final budget = Budget(4, 60_000, const Duration(seconds: 30), 2_048);
      await first.llm.complete(
        messages: const [],
        tools: const [],
        maxOutputTokens: budget.maxOutputTokens,
      );
      await second.llm.complete(
        messages: const [],
        tools: const [],
        maxOutputTokens: budget.maxOutputTokens,
      );

      final journal = getIt<JournalPort>();
      expect(await journal.modelCallsForRun(RunId('run-a')), hasLength(1));
      expect(await journal.modelCallsForRun(RunId('run-b')), hasLength(1));
    });

    test(
      'RunService resolves once an LlmPort and a JournalPort are bound',
      () async {
        configureCore(environment: 'test');
        tempDir = await Directory.systemTemp.createTemp(
          'injection_run_service_',
        );
        await registerJournal(directory: tempDir!.path);
        getIt.registerSingleton<LlmPort>(
          FakeLlm(
            (call, messages) =>
                Turn('done', Message.assistant('done'), const []),
          ),
        );

        final service = getIt<RunService>();

        expect(service, isA<RunService>());
        expect(identical(getIt<RunService>(), service), isTrue);
      },
    );

    test('fails only when resolved without an LlmPort', () {
      configureCore(environment: 'test');
      getIt.registerSingleton<JournalPort>(FakeJournal());

      AgentDepsFactory resolve() => getIt<AgentDepsFactory>();

      // Providers land in M3: the binding is lazy, so startup stays green and
      // only resolution fails.
      expect(
        resolve,
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('LlmPort'),
          ),
        ),
      );
    });

    test('the registered tuning reaches the factory and retries', () async {
      configureCore(environment: 'test');
      registerLlmTuning(
        callTimeout: const Duration(seconds: 42),
        retryAttempts: 3,
        redactionSecrets: const ['sekret'],
      );
      final llm = FakeLlm((call, messages) {
        if (call == 0) throw const LlmUnavailable(503, 'server unavailable');
        return Turn('done', Message.assistant('done'), const []);
      });
      getIt
        ..registerSingleton<LlmPort>(llm)
        ..registerSingleton<JournalPort>(FakeJournal());

      final factory = getIt<AgentDepsFactory>();

      expect(factory.callTimeout, const Duration(seconds: 42));
      expect(factory.retryAttempts, 3);
      expect(factory.redactionSecrets, const ['sekret']);

      await factory
          .forRun(RunId('run-tuning'))
          .llm
          .complete(messages: const [], tools: const [], maxOutputTokens: 128);

      expect(llm.requests, hasLength(2), reason: 'the first call was retried');
    });

    test('no registered tuning keeps no timeout and one call', () async {
      configureCore(environment: 'test');
      const error = LlmUnavailable(503, 'server unavailable');
      final llm = FakeLlm((call, messages) => throw error);
      getIt
        ..registerSingleton<LlmPort>(llm)
        ..registerSingleton<JournalPort>(FakeJournal());

      final factory = getIt<AgentDepsFactory>();

      expect(factory.callTimeout, isNull);
      expect(factory.retryAttempts, 0);

      await expectLater(
        factory
            .forRun(RunId('run-default'))
            .llm
            .complete(
              messages: const [],
              tools: const [],
              maxOutputTokens: 128,
            ),
        throwsA(same(error)),
      );
      expect(llm.requests, hasLength(1), reason: 'attempts 0 makes one call');
    });

    test('the registered context window reaches the factory', () {
      configureCore(environment: 'test');
      registerLlmContextWindow(4096);
      getIt
        ..registerSingleton<LlmPort>(
          FakeLlm(
            (call, messages) =>
                Turn('done', Message.assistant('done'), const []),
          ),
        )
        ..registerSingleton<JournalPort>(FakeJournal());

      final compaction = getIt<AgentDepsFactory>()
          .forRun(RunId('run-compaction'))
          .compaction;

      expect(compaction, isNotNull);
      expect(compaction!.windowTokens, 4096);
      expect(compaction.triggerFraction, compactionFraction);
      expect(compaction.keepRecent, 4);
    });

    test('registering a null window keeps compaction off', () {
      configureCore(environment: 'test');
      registerLlmContextWindow(null);
      getIt
        ..registerSingleton<LlmPort>(
          FakeLlm(
            (call, messages) =>
                Turn('done', Message.assistant('done'), const []),
          ),
        )
        ..registerSingleton<JournalPort>(FakeJournal());

      expect(
        getIt<AgentDepsFactory>().forRun(RunId('run-compaction')).compaction,
        isNull,
      );
    });
  });

  group('registerProfile', () {
    Profile profile({
      Map<Risk, Decision> riskRules = const {Risk.read: Decision.allow},
      Map<String, Risk> toolRisks = const {},
    }) => Profile(
      'assistant',
      'local',
      'assistant',
      ['weather__forecast'],
      Budget.standard(),
      riskRules,
      toolRisks,
    );

    Decision readDecision() => getIt<PolicyGate>().decide(
      tool: 'weather__forecast',
      risk: Risk.read,
      taints: {},
      caps: RunCapabilities(
        {'weather__forecast'},
        {},
        const [],
        MemoryRights.read,
      ),
    );

    Decision writeDecision() => getIt<PolicyGate>().decide(
      tool: 'weather__forecast',
      risk: Risk.write,
      taints: {},
      caps: RunCapabilities(
        {'weather__forecast'},
        {},
        const [],
        MemoryRights.read,
      ),
    );

    test('a skipped prompt file warns through the registered sink', () async {
      configureCore(environment: 'test');
      tempDir = Directory.systemTemp.createTempSync('alteri_prompt_seam_');
      final warnings = <String>[];
      registerPromptDirectory(tempDir!.path);
      registerPromptWarning(warnings.add);
      registerProfile(profile: profile());

      final messages = await getIt<ContextBuilder>().build(fakeRun());

      expect(warnings, hasLength(1));
      expect(warnings.single, contains('does not exist'));
      expect(messages.single.text, 'hello');
    });

    test('swaps the fail-closed defaults', () {
      configureCore(environment: 'test');
      registerProfile(
        profile: profile(
          toolRisks: const {'weather__forecast': Risk.destructive},
        ),
      );

      // The profile allows `read`...
      expect(readDecision(), Decision.allow);
      // ...and raises the declared risk of the tool.
      expect(
        getIt<AgentConfig>().riskFor('weather__forecast'),
        Risk.destructive,
      );
    });

    test('with no channel keeps the fail-closed policy', () {
      configureCore(environment: 'test');
      registerProfile(
        profile: profile(riskRules: const {Risk.write: Decision.ask}),
      );

      // No channel: the gate must deny the `ask` rule instead of leaving it
      // to `DenyAllApprovals`, which would refuse without ever prompting the
      // owner (a silent refusal). The approval service stays fail-closed.
      expect(writeDecision(), Decision.deny);
      expect(getIt<ApprovalService>(), isA<DenyAllApprovals>());
    });

    test('with a channel installs ChannelApprovalService', () {
      configureCore(environment: 'test');
      registerProfile(
        profile: profile(riskRules: const {Risk.write: Decision.ask}),
        channel: FakeApprovalChannel(true),
      );

      // The channel replaces the fail-closed default...
      expect(getIt<ApprovalService>(), isA<ChannelApprovalService>());
      // ...and an `ask` rule may now reach the owner.
      expect(
        getIt<PolicyGate>().decide(
          tool: 'weather__forecast',
          risk: Risk.write,
          taints: {},
          caps: RunCapabilities(
            {'weather__forecast'},
            {},
            const [],
            MemoryRights.read,
          ),
        ),
        Decision.ask,
      );
    });

    test('without a channel keeps DenyAllApprovals', () {
      configureCore(environment: 'test');
      registerProfile(profile: profile());

      expect(getIt<ApprovalService>(), isA<DenyAllApprovals>());
    });

    test('twice throws StateError', () {
      configureCore(environment: 'test');
      registerProfile(profile: profile());

      expect(() => registerProfile(profile: profile()), throwsStateError);
    });

    test('AgentDepsFactory resolves the profile-backed config', () {
      configureCore(environment: 'test');
      registerProfile(profile: profile());
      final journal = FakeJournal();
      getIt
        ..registerSingleton<LlmPort>(
          FakeLlm(
            (call, messages) =>
                Turn('done', Message.assistant('done'), const []),
          ),
        )
        ..registerSingleton<JournalPort>(journal);

      final deps = getIt<AgentDepsFactory>().forRun(RunId('run-a'));

      expect(identical(deps.policy, getIt<PolicyGate>()), isTrue);
      expect(identical(deps.config, getIt<AgentConfig>()), isTrue);
      expect(deps.config.riskFor('weather__forecast'), isNull);
      expect(
        deps.policy.decide(
          tool: 'weather__forecast',
          risk: Risk.read,
          taints: {},
          caps: RunCapabilities(
            {'weather__forecast'},
            {},
            const [],
            MemoryRights.read,
          ),
        ),
        Decision.allow,
      );
    });
  });

  group('ExtensionsBloc tool-risk admission', () {
    // The loaded extension declares `forecast` at the fail-closed
    // `Risk.external` (the declared risk of a loaded extension tool); a profile
    // rule below it is a lowering rule and must reject the load.
    final uri = Uri.parse('file:///ext/weather.aot');
    FakeLoadedExtension loadedExtension() => FakeLoadedExtension(
      manifest: _manifest('weather', tools: const ['forecast']),
      events: const Stream.empty(),
    );

    Future<FakeExtensionTransport> bindTransport(
      FakeLoadedExtension loaded,
    ) async {
      final transport = FakeExtensionTransport(loaded: loaded);
      await getIt.unregister<ExtensionTransport>();
      getIt.registerSingleton<ExtensionTransport>(transport);
      return transport;
    }

    test('a lowering rule rejects a load after registerProfile', () async {
      configureCore(environment: 'test');
      final loaded = loadedExtension();
      await bindTransport(loaded);
      registerProfile(
        profile: _riskProfile(const {'weather.forecast': Risk.read}),
      );

      final bloc = getIt<ExtensionsBloc>();
      addTearDown(bloc.close);
      bloc.add(ExtensionLoadRequestedEvent(extensionId: 'weather', uri: uri));

      await _settle(
        () => bloc.state.registry['weather'] == ExtensionLifecycle.crashed,
      );
      expect(bloc.state.registry['weather'], ExtensionLifecycle.crashed);
      // Rejected before `_register`: nothing loaded and the module was killed.
      expect(bloc.loaded, isEmpty);
      expect(loaded.killCount, 1);
    });

    test('the check is order-independent of registerProfile', () async {
      configureCore(environment: 'test');
      final loaded = loadedExtension();
      await bindTransport(loaded);
      // Resolve the bloc (and its RuntimeConfig closure) before the profile is
      // installed; the reader is called at spawn time.
      final bloc = getIt<ExtensionsBloc>();
      addTearDown(bloc.close);
      registerProfile(
        profile: _riskProfile(const {'weather.forecast': Risk.read}),
      );

      bloc.add(ExtensionLoadRequestedEvent(extensionId: 'weather', uri: uri));

      await _settle(
        () => bloc.state.registry['weather'] == ExtensionLifecycle.crashed,
      );
      expect(bloc.state.registry['weather'], ExtensionLifecycle.crashed);
      expect(bloc.loaded, isEmpty);
      expect(loaded.killCount, 1);
    });

    test('a non-lowering rule admits the same extension', () async {
      configureCore(environment: 'test');
      final loaded = loadedExtension();
      await bindTransport(loaded);
      registerProfile(
        profile: _riskProfile(const {'weather.forecast': Risk.destructive}),
      );

      final bloc = getIt<ExtensionsBloc>();
      addTearDown(bloc.close);
      bloc.add(ExtensionLoadRequestedEvent(extensionId: 'weather', uri: uri));

      await _settle(
        () => bloc.state.registry['weather'] == ExtensionLifecycle.loaded,
      );
      expect(bloc.loaded, hasLength(1));
      expect(loaded.killCount, 0);
    });
  });
}

/// A manifest in the shape `extensions_bloc_test.dart` builds.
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

Profile _riskProfile(Map<String, Risk> toolRisks) => Profile(
  'assistant',
  'local',
  'assistant',
  const [],
  Budget.standard(),
  const {Risk.read: Decision.allow},
  toolRisks,
);

/// Polls [done] until it holds, or fails after a short timeout.
Future<void> _settle(bool Function() done) async {
  for (var i = 0; i < 200; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('ExtensionsBloc did not settle');
}

/// A [ModelProvider] with a fixed [kind] for the DI tests.
final class _FakeProvider implements ModelProvider {
  new(this.kind);

  @override
  final String kind;

  @override
  Map<String, Object?> get optionsSchema => const <String, Object?>{};

  @override
  Future<LlmCapabilities> probe(Map<String, Object?> options) async =>
      LlmCapabilities(false, false, false, null);

  @override
  LlmPort create(Map<String, Object?> options, LlmCapabilities capabilities) =>
      FakeLlm(
        (call, messages) => Turn('done', Message.assistant('done'), const []),
      );
}

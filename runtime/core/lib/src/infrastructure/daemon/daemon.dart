// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:yaml/yaml.dart';

import '../../application/agent/checkpoint_recorder.dart';
import '../../application/agent/run_result.dart';
import '../../application/agent/tool_set.dart';
import '../../application/approval/api_approval_channel.dart';
import '../../application/approval/approval_channel.dart';
import '../../application/approval/approval_decision_sink.dart';
import '../../application/approvals_bloc.dart';
import '../../application/config/configuration_exception.dart';
import '../../application/config/lsp_config_loader.dart';
import '../../application/config/mcp_config_loader.dart';
import '../../application/config/models_config_loader.dart';
import '../../application/config/profile_loader.dart';
import '../../application/config/trigger_config_loader.dart';
import '../../application/extensions_bloc.dart';
import '../../application/host_api.dart';
import '../../application/memory_backend_registry.dart';
import '../../application/run_host_scope.dart';
import '../../application/run_service.dart';
import '../../application/scheduler_bloc.dart';
import '../../application/state_publisher.dart';
import '../../application/triggers_cubit.dart';
import '../../di/injection.dart';
import '../../di/provider_registry.dart';
import '../../domain/ids.dart';
import '../../domain/model_config.dart';
import '../../domain/ports/journal_port.dart';
import '../../domain/ports/llm_port.dart';
import '../../domain/ports/manifest_verifier.dart';
import '../../domain/ports/transcript_port.dart';
import '../../domain/ports/trigger_rejection_store_port.dart';
import '../../domain/ports/trigger_run_starter_port.dart';
import '../../domain/ports/trigger_store_port.dart';
import '../../domain/profile.dart';
import '../../domain/run.dart';
import '../../domain/trigger.dart';
import '../extension/extension_installer.dart';
import '../extension/isolate_extension_transport.dart';
import '../journal/hive_journal.dart';
import '../journal/hive_trigger_rejection_store.dart';
import '../journal/hive_trigger_store.dart';
import '../paths.dart';
import '../server/auth.dart';
import '../server/doctor.dart';
import '../server/http_api.dart';
import '../server/pairing.dart';
import '../server/routes.dart';
import '../server/scope.dart';
import '../server/token_store.dart';
import 'daemon_config.dart';
import 'host_filesystem.dart';
import 'instance_lock.dart';
import 'run_registry.dart';
import 'stop_signal.dart';

/// The composition root and lifecycle of the local daemon
/// (docs/spec/deployment.md, sections 18.1–18.3; docs/plan/M4.md Step 9).
///
/// The daemon owns the path and the lifetime of every long-lived component
/// (Q10): it resolves [HomePaths], acquires the single-instance lock, opens
/// the journal, registers the profile and the model port in the container,
/// builds the `shelf` server from [HttpApi] with the Step 5 resource ports
/// wired to real adapters, and serves it. [start] brings it up; [stop] runs
/// the section 18.2 shutdown sequence in order.
///
/// The business logic lives here, in the core. The `bin` entry point (Step 11)
/// only parses arguments and calls [start] and [stop]; a test drives the same
/// API with fakes and a temporary `ALTERIONE_HOME`.
final class Daemon {
  /// Creates the daemon over the resolved [paths] and merged [config].
  ///
  /// [serverInfo] is advertised on `GET /v1/info`. [shutdownTimeout] bounds
  /// step 2 of the shutdown (default 30 s, section 18.2). [environment] is the
  /// process environment the config loader reads `ALTERIONE_*` from; it
  /// defaults to [Platform.environment] and is injectable so a test does not
  /// touch the real environment.
  // The named parameters are public, so they are not initializing formals.
  new({
    required HomePaths paths,
    required DaemonConfig config,
    required ServerInfo serverInfo,
    this._shutdownTimeout = const Duration(seconds: 30),
    Map<String, String>? environment,
    // ignore: prefer_initializing_formals
  }) : _paths = paths,
       // ignore: prefer_initializing_formals
       _config = config,
       // ignore: prefer_initializing_formals
       _serverInfo = serverInfo,
       _environment = environment ?? Platform.environment;

  final HomePaths _paths;
  final DaemonConfig _config;
  final ServerInfo _serverInfo;
  final Duration _shutdownTimeout;
  final Map<String, String> _environment;

  HttpServer? _server;
  InstanceLock? _lock;
  RunRegistry? _runs;
  bool _started = false;
  bool _shuttingDown = false;
  StopSignal? _stopSignal;
  StreamSubscription<void>? _stopSubscription;

  /// The API channel [start] built when the caller injected none, disposed in
  /// [stop]. An injected channel belongs to the caller and is never stored
  /// here.
  ApiApprovalChannel? _apiChannel;

  final Completer<void> _stopped = Completer<void>();

  /// The profile the daemon runs, loaded from the merged config.
  Profile get profile => _profile!;
  Profile? _profile;

  /// The extension trust/install status after [start], for `_serve` to print.
  ///
  /// `null` before [start]. After start it is the trust anchor state the daemon
  /// installed (configured, not configured, or invalid); the detail is
  /// secret-free.
  ExtensionTrustStatus? get extensionTrustStatus => _installer?.status;
  ExtensionInstaller? _installer;

  /// The port the server listens on, available after [start].
  int get port => _server?.port ?? 0;

  /// The run registry backing `/v1/runs`, available after [start].
  RunRegistry get runs => _runs!;

  /// Whether the daemon is accepting new runs (started and not shutting down).
  bool get isAcceptingRuns => _started && !_shuttingDown;

  /// The `mcp` configuration block as a JSON map the built-in context delivers
  /// to the built-in extensions (M8 Step 4; Option B).
  ///
  /// Derived from the parsed [McpServerSpec] list so the core never imports
  /// `extensions/mcp` (AGENTS.md invariant 1); an absent block yields an empty
  /// `servers` map.
  Object? get mcpBlock => mcpBlockFromSpecs(_config.mcpServers);

  /// The `lsp` configuration block as a JSON map the built-in context delivers
  /// to the built-in extensions (M7 Step 7; Option B).
  ///
  /// Derived from the parsed [LspServerSpec] list so the core never imports
  /// `extensions/lsp` (AGENTS.md invariant 1); an absent block yields an empty
  /// `servers` map.
  Object? get lspBlock => lspBlockFromSpecs(_config.lspServers);

  /// The parsed triggers from the `triggers/` directory (section 14.1), empty
  /// when the directory is absent. The scheduler (Step 3) consumes these.
  List<TriggerSpec> get triggers => _config.triggers;

  /// The validated `models` entries (docs/spec/providers.md, section 12.3),
  /// keyed by model id. The composition root uses this to build the provider's
  /// options for the profile's model.
  Map<String, ModelConfig> get models => _config.models;

  /// Completes when [stop] has finished the section 18.2 shutdown sequence.
  ///
  /// The composition root awaits it to exit after a stop signal (SIGTERM or
  /// the Windows IPC stop endpoint) has driven [stop]. It never completes if
  /// the daemon was never started.
  Future<void> get stopped => _stopped.future;

  /// Builds the daemon from the environment and CLI flags, loading the
  /// configuration and the profile (section 14.2 merge).
  ///
  /// This is the factory the `bin` entry point calls: it reads
  /// `alterione.yaml` and the profile file from the configuration directory,
  /// merges the `ALTERIONE_*` environment and the CLI flags, and loads the
  /// profile through [ProfileLoader]. [cliFlags] are the already-parsed
  /// `--key value` flags.
  static Future<Daemon> load({
    required HomePaths paths,
    Map<String, String>? environment,
    Map<String, String> cliFlags = const {},
    ServerInfo? serverInfo,
    Duration shutdownTimeout = const Duration(seconds: 30),
  }) async {
    final env = environment ?? Platform.environment;
    final loader = const DaemonConfigLoader();
    final configFile = _readIfExists(
      _join(paths.config, DaemonConfigLoader.fileName),
    );
    final profileFile = _readIfExists(
      _join(
        _join(paths.config, 'profiles'),
        DaemonConfigLoader.profileFileName,
      ),
    );
    final config = loader.load(
      fileYaml: configFile,
      profileFileYaml: profileFile,
      environment: env,
      cliFlags: cliFlags,
    );
    // Parse the `mcp` block (section 28.3) into core-owned specs; absent block
    // yields an empty list. The core never imports `extensions/mcp`
    // (AGENTS.md invariant 1); the specs are the serializable hand-off.
    final mcpBlock = config.layers['mcp'];
    final mcpServers = mcpBlock is Map
        ? await const McpConfigLoader().load(
            Map<String, Object?>.from(mcpBlock),
          )
        : const <McpServerSpec>[];
    // Parse the `lsp` block (section 28.2) into core-owned specs; absent block
    // yields an empty list. The core never imports `extensions/lsp`
    // (AGENTS.md invariant 1); the specs are the serializable hand-off.
    final lspBlock = config.layers['lsp'];
    final lspServers = lspBlock is Map
        ? await const LspConfigLoader().load(
            Map<String, Object?>.from(lspBlock),
          )
        : const <LspServerSpec>[];
    // Parse every `triggers/*.yaml` file (section 14.1) into core-owned specs;
    // an absent directory yields an empty list. The core never imports a
    // scheduler (AGENTS.md invariant 1); the specs are the serializable hand-off.
    final triggers = await _loadTriggers(_join(paths.config, 'triggers'), env);
    // Parse the `models` block (docs/spec/providers.md, section 12.3) into
    // core-owned values; an absent block yields an empty map. Substitution of
    // `${env:NAME}` happens inside the loader, before validation.
    final modelsBlock = config.layers['models'];
    final Map<String, ModelConfig> models;
    if (modelsBlock == null) {
      models = const <String, ModelConfig>{};
    } else if (modelsBlock is Map) {
      models = await ModelsConfigLoader(env: env)
          .load(Map<String, Object?>.from(modelsBlock));
    } else {
      throw const ConfigurationException(
        'the "models" block must be a mapping',
      );
    }
    final mergedConfig = DaemonConfig(
      layers: config.layers,
      profile: config.profile,
      mcpServers: mcpServers,
      lspServers: lspServers,
      triggers: triggers,
      models: models,
    );
    // The profile runs the full section 14.3 pipeline (substitute, validate,
    // map) on the merged profile map; `parse` is the map entry point that
    // applies the semantic checks and the domain mapping.
    final profile = ProfileLoader(env: env).parse(config.profile);
    return Daemon(
      paths: paths,
      config: mergedConfig,
      serverInfo: serverInfo ?? _defaultServerInfo(),
      shutdownTimeout: shutdownTimeout,
      environment: env,
    ).._profile = profile;
  }

  /// Acquires the lock, opens the journal, registers the profile and the model
  /// port, builds the server, and starts serving.
  ///
  /// Throws [StateError] when the lock is held by another instance (the
  /// message is clear and the caller exits non-zero), when the daemon is
  /// already started, or when [registerLlmPort] is required but no port was
  /// bound. [llm] is the model port the runs use; [approvalChannel] overrides
  /// the interactive approval transport, and when it is `null` the daemon
  /// builds an `ApiApprovalChannel` over the shared `ApprovalDecisionSink`, so
  /// an `ask` rule waits for `POST /v1/approvals/{id}`
  /// (docs/adr/0045-api-approval-transport.md). [toolRegistry], when given,
  /// replaces the empty default so a run can call tools (the e2e and daemon
  /// tests inject one; production builds it from the loaded extensions).
  /// [stopSignal], when given, is the platform stop source (section 18.7,
  /// T20): the daemon calls [stop] when it emits, so Windows stops without
  /// SIGTERM. On Linux/macOS the caller passes none and stops on SIGTERM.
  ///
  /// [contextWindowTokens] is the provider's reported context window
  /// (ADR-0031). The composition root passes it after probing the provider;
  /// `null` (the default, and the only value when the provider reports none)
  /// turns context compaction off.
  ///
  /// [callTimeout], [retryAttempts], and [redactionSecrets] are the provider
  /// decorator settings the composition root reads from the profile's `models`
  /// entry (ADR-0051). Their defaults (no timeout, one call, no secret) keep
  /// today's behaviour when no `models` block exists.
  Future<void> start({
    required LlmPort llm,
    ApprovalChannel? approvalChannel,
    PairingService? pairing,
    ToolRegistry? toolRegistry,
    List<MemoryBackendHandle> memoryBackends = const <MemoryBackendHandle>[],
    MemoryBackendPortResolver? memoryBackendResolver,
    StopSignal? stopSignal,
    int? contextWindowTokens,
    Duration? callTimeout,
    int retryAttempts = 0,
    Iterable<String> redactionSecrets = const <String>[],
  }) async {
    if (_started) throw StateError('The daemon is already started');
    final lock = InstanceLock.acquire(_paths.data);
    switch (lock) {
      case LockHeld(:final message):
        throw StateError(message);
      case LockAcquired(:final lock):
        _lock = lock;
    }

    try {
      configureCore(environment: 'prod');
      // The context builder reads the profile's `.prompt` file from the
      // configuration `prompts/` directory (section 14.1). Installing the
      // directory before `RunService` is first resolved lets the builder use
      // it; an absent file still falls back to the built-in context. The
      // builder's `dart:developer` default is invisible without a VM service,
      // so the daemon reports a skipped prompt file on stderr.
      registerPromptDirectory(_join(_paths.config, 'prompts'));
      registerPromptWarning((message) => stderr.writeln('warning: $message'));
      // Install the configured daily spending limit before any run is resolved,
      // so the agent deps capture the daemon-wide ledger (section 29.5).
      registerDailySpendLimit(_config.dailyTokenLimit);
      // The provider's reported context window drives compaction (ADR-0031).
      // A null window (including the default when the caller passes none) turns
      // compaction off, exactly as before the feature landed.
      registerLlmContextWindow(contextWindowTokens);
      // The decorator settings of the profile's models entry reach the agent
      // deps factory before it is first resolved (ADR-0051). The defaults keep
      // today's behaviour when no models block exists.
      registerLlmTuning(
        callTimeout: callTimeout,
        retryAttempts: retryAttempts,
        redactionSecrets: redactionSecrets,
      );
      await registerJournal(directory: _paths.journalDirectory);
      // The trigger last-fire/next-fire box opens next to the journal, with the
      // same durability (docs/spikes/m9-triggers-services.md, decision 1).
      await registerTriggerStore(directory: _paths.journalDirectory);
      // Install the real trust anchor, verifier, approval reader, and transport
      // before the first `ExtensionsBloc` is built (it captures the transport
      // and approvals at construction). A missing or invalid `trust.yaml` fails
      // closed: the verifier trusts nothing and the status names the reason.
      final installer = ExtensionInstaller(
        configDir: Directory(_paths.config),
        dataExtensionsDir: Directory('${_paths.data}/extensions'),
      );
      _installer = installer;
      await registerExtensionSigning(
        verifier: installer.verifier,
        approvals: installer.approvals,
      );
      registerExtensionTransport(
        IsolateExtensionTransport(
          verifier: installer.verifier,
          publisher: getIt<StatePublisher>(),
          approvals: installer.approvals,
        ),
      );
      _profile ??= ProfileLoader(env: _environment).parse(_config.profile);
      // The API is the default interactive transport: `null` means the daemon
      // builds the channel that waits for `POST /v1/approvals/{id}`
      // (docs/adr/0045-api-approval-transport.md). `registerProfile` still
      // derives `hasInteractiveChannel` from the channel, so policy is
      // unchanged.
      final ApprovalChannel channel;
      if (approvalChannel != null) {
        channel = approvalChannel;
      } else {
        channel = _apiChannel = ApiApprovalChannel(
          getIt<ApprovalDecisionSink>(),
        );
      }
      registerProfile(profile: _profile!, channel: channel);
      registerLlmPort(llm);
      _registerMemoryBackends(memoryBackends, memoryBackendResolver);
      if (toolRegistry != null) {
        // Replace the fail-closed empty registry before RunService is first
        // resolved, so the agent deps capture the injected tools.
        if (getIt.isRegistered<ToolRegistry>()) {
          await getIt.unregister<ToolRegistry>();
        }
        getIt.registerSingleton<ToolRegistry>(toolRegistry);
      }
      // Validate the profile's tool-risk overrides against the risks the tools
      // present at startup declare (built-ins). The profile was registered before
      // the registry was populated, so this is the first point their risks are
      // known. Loaded AOT extensions register tools later and are not part of this
      // snapshot; `ExtensionsBloc` applies the same `validateToolRisks` check when
      // it admits a loaded extension, so a lowering rule for an extension tool
      // rejects the load instead of passing silently.
      final declaredRisks = <String, Risk>{
        for (final spec in getIt<ToolRegistry>().snapshot(_profile!.id).specs)
          spec.name: spec.risk,
      };
      _profile!.validateToolRisks(declaredRisks);
      // Deliver the validated configuration blocks (for example `mcp`, `lsp`) to
      // the loaded-extension transport before any extension is loaded, so a
      // spawned extension reads its own block through `ExtensionContext.config`
      // (M8 Step 4 / M7 Step 7; Option B).
      getIt<ExtensionsBloc>().useConfigBlocks({
        'mcp': mcpBlockFromSpecs(_config.mcpServers),
        'lsp': lspBlockFromSpecs(_config.lspServers),
      });

      // Enqueue the verified modules after the transport, approvals, and config
      // blocks are in place. A pair that failed verification was
      // already skipped by `install()` and is recorded in `rejected`, so it is
      // never handed to the bloc.
      for (final module in await installer.install()) {
        getIt<ExtensionsBloc>().add(
          ExtensionLoadRequestedEvent(extensionId: module.id, uri: module.uri),
        );
      }

      final service = getIt<RunService>();
      final publisher = getIt<StatePublisher>();
      final journal = getIt<JournalPort>();
      final approvalsBloc = getIt<ApprovalsBloc>();
      final registry = RunRegistry(
        service: service,
        journal: journal,
        publisher: publisher,
        restorer: _buildCheckpointRestorer(),
        hostScope: _buildHostScope(),
      )..profile = _profile!;
      _runs = registry;

      // The scheduler starts triggered runs through the registry (Step 3): the
      // bloc holds no policy and no `dart:io`, it calls this narrow port. The
      // adapter publishes `trigger.fired` after the run is created so a client
      // watching `StateTopic.triggers` sees the fire (Step 6).
      await registerTriggerRunStarter(_TriggerRunStarter(registry, publisher));
      final scheduler = getIt<SchedulerBloc>();
      scheduler.useTriggers(_config.triggers);
      // The webhook receiver admits events through the same cubit (Step 5): it
      // enforces depth/rate/enabled and starts the run. Wire the loaded specs now
      // (deferred from Step 4). The rejection log is durable (ADR-0047), so the
      // cubit seeds its observable log from the store before any event arrives.
      final triggersCubit = getIt<TriggersCubit>()
        ..useRejectionStore(getIt<TriggerRejectionStorePort>());
      await triggersCubit.useTriggers(_config.triggers);
      // Register every loaded trigger and seed the cubit's `enabled` flag from
      // the spec, so the flag the API/webhook/scheduler read is authoritative
      // (M9 Step 6). `register` starts a new trigger disabled, so an enabled
      // spec is flipped on explicitly.
      for (final spec in _config.triggers) {
        triggersCubit.register(spec.id);
        if (spec.enabled) triggersCubit.setEnabled(spec.id, true);
      }
      // Publish `trigger.fired` when a trigger starts a run (Step 6): the run
      // starter adapter emits the event on the triggers topic after the run is
      // created, so a client watching `StateTopic.triggers` sees the fire.
      // A trigger whose next-fire is in the past produces exactly one run at
      // startup (missed-run collapse, section 8.7). No triggers, no event.
      if (_config.triggers.isNotEmpty) {
        scheduler.add(const SchedulerStartedEvent());
      }

      final token = TokenStore(_paths.config).loadOrCreate();
      final tokenResolver = _TokenMapResolver({token: _ownerToken()});

      final api = HttpApi(
        serverInfo: _serverInfo,
        allowedHosts: _allowedHosts(),
        pairing: pairing ?? PairingService(),
        tokenResolver: tokenResolver,
        runs: registry,
        approvals: _ApprovalsResource(
          approvalsBloc,
          getIt<ApprovalDecisionSink>(),
        ),
        extensions: ExtensionsResource(getIt<ExtensionsBloc>(), _paths),
        triggers: _TriggersResource(
          triggersCubit,
          _config.triggers,
          getIt<TriggerStorePort>(),
          publisher,
        ),
        webhook: _WebhookResource(triggersCubit, _config.triggers),
        doctor: _DoctorResource(
          config: _config,
          registry: getIt<ProviderRegistry>(),
          extensions: getIt<ExtensionsBloc>(),
          verifier: getIt<ManifestVerifier>(),
          trust: _trustFacts(installer),
          rejected: installer.rejected,
          fetch: _defaultToolsFetch,
        ),
        publisher: publisher,
        journal: journal,
      );

      // The shutdown guard (section 18.2, step 1): once [_shuttingDown] flips,
      // a request that would start or drive a run gets `503 shutting_down`
      // before it reaches the resource port. Reads stay served so a client can
      // drain state while the daemon stops.
      final handler = const Pipeline()
          .addMiddleware(_shutdownGuard)
          .addHandler(api.handler);
      _server = await shelf_io.serve(
        handler,
        _config.bindHost,
        _config.bindPort,
      );
      _started = true;

      // The platform stop source (section 18.7, T20): a Windows logon task has
      // no SIGTERM, so the daemon listens for the IPC stop endpoint and runs the
      // same [stop] sequence when it emits. A no-op signal never emits.
      if (stopSignal != null) {
        _stopSignal = stopSignal;
        _stopSubscription = stopSignal.onStop.listen((_) => stop());
      }
    } on ConfigurationException {
      // Tear down what start() opened before the profile was rejected, in
      // stop()'s order (extensions, then Hive), so a retry can reopen the same
      // home. A close error must not mask the configuration error; the lock
      // release and container reset always run.
      try {
        try {
          final api = _apiChannel;
          if (api != null) await api.dispose();
          _apiChannel = null;
          if (getIt.isRegistered<ApprovalDecisionSink>()) {
            getIt<ApprovalDecisionSink>().close();
          }
          if (getIt.isRegistered<ExtensionsBloc>()) {
            await getIt<ExtensionsBloc>().close();
          }
          if (getIt.isRegistered<HiveJournal>()) {
            await getIt<HiveJournal>().close();
          }
          if (getIt.isRegistered<HiveTriggerStore>()) {
            await getIt<HiveTriggerStore>().close();
          }
          if (getIt.isRegistered<HiveTriggerRejectionStore>()) {
            await getIt<HiveTriggerRejectionStore>().close();
          }
        } on Object {
          // The configuration error wins over a failing close.
        }
      } finally {
        _lock?.release();
        _lock = null;
        await getIt.reset();
      }
      rethrow;
    }
  }

  /// Builds the checkpoint restorer for a `task` run's workspace, or `null` when
  /// the profile has no task workspace (docs/spec/task-mode.md, section 29.2).
  ///
  /// The owner drives a restore through `RunRegistry.restoreRun`; the restorer
  /// reads a restorable file's content from the artifact store and writes it back
  /// through the same confined `dart:io` file system rooted at the run's
  /// workspace. A profile without a `workspace` block leaves restore unavailable
  /// (the registry then reports a conflict).
  CheckpointRestorer? _buildCheckpointRestorer() {
    final workspace = _profile?.taskConfig?.workspace;
    if (workspace == null) return null;
    final store = getIt<TranscriptPort>();
    return StoreCheckpointRestorer(
      store: store,
      writer: DaemonHostFileSystem(workspace.root),
    );
  }

  /// Builds the per-run host scope a host-call resolves against (ADR-0030).
  ///
  /// The scope is built for every run: the journal and transcript are
  /// registered by the time the registry is built. For a rooted run the
  /// built-in `workspace` extension (the only built-in that makes host-calls in
  /// the MVP) is granted `host.fs:<root>`, so `workspace__write`/`patch` reach
  /// the real [DaemonHostApiFactory] and take a [StoreCheckpointRecorder]
  /// checkpoint before the file changes (docs/spec/task-mode.md, section 29.2).
  /// It also grants `host.shell` when the profile configures a non-empty
  /// `shell_allowlist`; with no allowlist shell stays forbidden, so only
  /// allowlisted argv prefixes can run at the host boundary (section 29.1). A
  /// run with no root (a chat run) gets [EffectiveApproval.none] as its
  /// built-in grant and a factory whose filesystem rejects every path. The
  /// secrets, net, and memory seams are fail-closed: the workspace file
  /// operations do not use them.
  RunHostScope Function(RunId runId, String? root) _buildHostScope() {
    final journal = getIt<JournalPort>();
    final transcript = getIt<TranscriptPort>();
    final shellAllowlist =
        _profile?.taskConfig?.shellAllowlist ?? const <List<String>>[];
    return (RunId runId, String? root) => RunHostScope(
      runId: runId,
      root: root,
      factory: DaemonHostApiFactory(
        root: root,
        secrets: const FailClosedSecretStore(),
        net: const FailClosedHostNet(),
        memory: const FailClosedMemoryPort(),
        journal: journal,
        transcript: transcript,
        runId: runId,
        shellAllowlist: shellAllowlist,
      ),
      builtInExtensionId: 'workspace',
      builtInApproval: root == null
          ? EffectiveApproval.none()
          : workspaceHostApproval(root: root, shellAllowlist: shellAllowlist),
    );
  }

  /// Registers the built-in memory backend handles the generated entry
  /// collected, through the same [MemoryBackendRegistry] the loaded-extension
  /// path uses (docs/spec/extensions.md, section 11.6; M5 Step 14).
  ///
  /// Built-in extensions run in the build's own isolate and hand the host an
  /// opaque [MemoryBackendHandle]; [resolver] (supplied by the composition
  /// root, the only code that names both the extension and the core) turns it
  /// into a [MemoryPort]. The MVP has a single memory backend, so the handles
  /// are registered under the `built-in` id. A `null` resolver leaves the
  /// registry fail-closed.
  void _registerMemoryBackends(
    List<MemoryBackendHandle> handles,
    MemoryBackendPortResolver? resolver,
  ) {
    if (handles.isEmpty || resolver == null) return;
    final registry = getIt<MemoryBackendRegistry>();
    for (final handle in handles) {
      registry.registerFromHandle('built-in', handle, resolver: resolver);
    }
  }

  /// Runs the section 18.2 shutdown sequence in order
  /// (docs/spec/deployment.md, section 18.2).
  ///
  /// 1. New runs get `503 shutting_down`: [_shuttingDown] flips first, so the
  ///    shutdown guard answers a run-mutating request with 503 before it
  ///    reaches the resource port.
  /// 2. Active tool calls finish, up to [shutdownTimeout].
  /// 3. Unfinished runs are marked `interrupted`.
  /// 4. SSE clients receive `server.shutdown`.
  /// 5. Extensions are unloaded.
  /// 6. Hive is flushed and the lock is released.
  ///
  /// After the timeout the remaining work is forced: the server is closed and
  /// the journal and lock are released regardless. Idempotent: a second call
  /// is a no-op.
  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    // 1. Refuse new runs from here on.
    _shuttingDown = true;

    // Stop listening for the platform stop source; the shutdown is under way.
    await _stopSubscription?.cancel();
    _stopSubscription = null;

    // 2. Let active tool calls finish, bounded by the shutdown timeout.
    final registry = _runs;
    final active = registry?.activeExecutions ?? const <Future<RunResult>>[];
    if (active.isNotEmpty) {
      try {
        await Future.wait(active).timeout(_shutdownTimeout);
      } on TimeoutException {
        // Force path: fall through and mark whatever is left interrupted.
      }
    }

    // 3. Mark unfinished runs interrupted (journalled and published).
    await registry?.markUnfinishedInterrupted();

    final publisher = getIt.isRegistered<StatePublisher>()
        ? getIt<StatePublisher>()
        : null;
    // 4. Tell SSE clients the server is shutting down.
    publisher?.publish(
      StateTopic.runs,
      ServerShutdown(at: DateTime.now().toUtc()),
    );

    // 5. Extensions are unloaded (the registry is drained in M5; closing the
    //    bloc drops the registry here).
    if (getIt.isRegistered<ExtensionsBloc>()) {
      await getIt<ExtensionsBloc>().close();
    }

    // Close the server so new connections are refused.
    await _server?.close(force: true);
    _server = null;

    // Deny any ask that still waits for a decision and stop the default API
    // channel observing the sink, so no run waits past shutdown
    // (docs/adr/0045-api-approval-transport.md).
    final api = _apiChannel;
    if (api != null) await api.dispose();
    _apiChannel = null;
    if (getIt.isRegistered<ApprovalDecisionSink>()) {
      getIt<ApprovalDecisionSink>().close();
    }

    // 6. Flush Hive and release the lock.
    if (getIt.isRegistered<HiveJournal>()) {
      await getIt<HiveJournal>().close();
    }
    if (getIt.isRegistered<HiveTriggerStore>()) {
      await getIt<HiveTriggerStore>().close();
    }
    if (getIt.isRegistered<HiveTriggerRejectionStore>()) {
      await getIt<HiveTriggerRejectionStore>().close();
    }
    _lock?.release();
    _lock = null;
    if (getIt.isRegistered<ApprovalsBloc>()) {
      await getIt<ApprovalsBloc>().close();
    }
    if (getIt.isRegistered<SchedulerBloc>()) {
      await getIt<SchedulerBloc>().close();
    }
    if (getIt.isRegistered<TriggersCubit>()) {
      await getIt<TriggersCubit>().close();
    }
    await getIt.reset();

    // Release the platform stop source (the IPC endpoint socket), then signal
    // the composition root that the shutdown is complete.
    await _stopSignal?.close();
    _stopSignal = null;
    if (!_stopped.isCompleted) _stopped.complete();
  }

  Set<String> _allowedHosts() => const {'localhost', '127.0.0.1'};

  DeviceToken _ownerToken() => DeviceToken('owner', const {
    Scope.read,
    Scope.readIo,
    Scope.run,
    Scope.approve,
    Scope.admin,
  });

  /// The shutdown guard middleware (section 18.2, step 1).
  ///
  /// While [_shuttingDown] is set, a `POST` that would create or drive a run
  /// (`/v1/runs` and its `:action` routes) is answered `503 shutting_down`
  /// before it reaches the resource port. Reads and the public routes stay
  /// served so a client can drain state during the stop.
  Middleware get _shutdownGuard {
    return (Handler inner) {
      return (Request request) async {
        if (!_shuttingDown) return await inner(request);
        final path = request.url.path;
        final isRunMutation =
            request.method == 'POST' &&
            (path == 'v1/runs' || path.startsWith('v1/runs/'));
        if (isRunMutation) {
          return Response(
            503,
            body: ApiErrorCode.shuttingDown,
            headers: const {'content-type': 'text/plain; charset=utf-8'},
          );
        }
        return await inner(request);
      };
    };
  }

  // The major protocol version the daemon speaks (docs/spec/api.md, section
  // 16.5). A client refuses a missing or different major version, so the
  // default info must advertise it; keep in sync with `supportedProtocolVersion`
  // in packages/client.
  static const int _defaultProtocolVersion = 1;

  static ServerInfo _defaultServerInfo() => ServerInfo(
    protocolVersion: _defaultProtocolVersion,
    sdk: _sdkVersion(),
    capabilities: const ['sse'],
  );

  static String _sdkVersion() {
    // The SDK version is stamped by the build; a constant keeps the daemon
    // free of a Platform.version parse at startup.
    return '3.14.0';
  }

  static String? _readIfExists(String path) {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  /// Loads every `*.yaml` file in the `triggers/` directory (section 14.1) and
  /// merges the parsed specs. An absent directory yields an empty list; a file
  /// that fails the section 14.3 pipeline raises [ConfigurationException].
  static Future<List<TriggerSpec>> _loadTriggers(
    String directory,
    Map<String, String> env,
  ) async {
    final dir = Directory(directory);
    if (!dir.existsSync()) return const <TriggerSpec>[];
    final loader = TriggerConfigLoader(env: env);
    final specs = <TriggerSpec>[];
    final files =
        dir
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.yaml'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final Object? document;
      try {
        document = loadYaml(file.readAsStringSync());
      } on YamlException catch (error) {
        throw ConfigurationException(
          'invalid YAML in ${file.path}: ${error.message}',
        );
      }
      if (document is! Map) {
        throw ConfigurationException('${file.path} must be a YAML mapping');
      }
      specs.addAll(await loader.load(Map<String, Object?>.from(document)));
    }
    loader.validateUniqueIds(specs);
    return specs;
  }

  static String _join(String base, String suffix) {
    final b = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    return '$b/$suffix';
  }
}

/// A [TokenResolver] backed by a fixed token-to-device map.
final class _TokenMapResolver implements TokenResolver {
  new(this._tokens);
  final Map<String, DeviceToken> _tokens;
  @override
  DeviceToken? resolve(String token) => _tokens[token];
}

/// The real [TriggerRunStarterPort] over [RunRegistry]
/// (docs/plan/M9.md Step 3).
///
/// The scheduler and the webhook cubit call this to start a triggered run; the
/// adapter builds a [RunCreateRequest] in the trigger's mode so the registry
/// stays the single place a run is created (docs/spikes/m9-triggers-services.md,
/// decision 3). After the run is created it publishes [TriggerFired] on
/// [StateTopic.triggers] with the [triggerId] the caller passed, carrying the
/// new run id, so a subscriber sees the fire (M9 Step 6). The starter publishes
/// exactly once per fire: the scheduler passes `spec.id`, the webhook passes the
/// resolved trigger id.
final class _TriggerRunStarter implements TriggerRunStarterPort {
  new(this._registry, this._publisher);
  final RunRegistry _registry;
  final StatePublisher _publisher;

  @override
  Future<void> start({
    required String triggerId,
    required String profile,
    required String input,
    required RunMode mode,
  }) async {
    final view = await _registry.createRun(
      RunCreateRequest(profile: profile, input: input, mode: mode),
    );
    _publisher.publish(
      StateTopic.triggers,
      TriggerFired(
        at: DateTime.now().toUtc(),
        triggerId: triggerId,
        runId: view.id,
      ),
    );
  }
}

/// The real [WebhookResourcePort] over [TriggersCubit] and the loaded specs
/// (docs/spec/api.md, section 16.3; docs/plan/M9.md Step 5).
///
/// [webhookSecret] returns the resolved `webhookSecret` of the matching webhook
/// trigger, or `null` when the id is unknown or is not a webhook trigger (a 404
/// in the route). [deliver] builds the depth-0 [TriggerEvent] for a fresh chain
/// and admits it through the cubit, which enforces depth/rate and starts the
/// run. A trigger whose spec is disabled starts no run and reports
/// [WebhookDelivery.disabled]; otherwise the cubit's admit/drop is reported as
/// [WebhookDelivery.started] or [WebhookDelivery.dropped].
final class _WebhookResource implements WebhookResourcePort {
  new(this._cubit, this._specs);
  final TriggersCubit _cubit;
  final List<TriggerSpec> _specs;

  @override
  List<int>? webhookSecret(String id) {
    for (final spec in _specs) {
      if (spec.id == id && spec.webhookSecret != null) {
        return utf8.encode(spec.webhookSecret!);
      }
    }
    return null;
  }

  @override
  Future<WebhookDelivery> deliver(String id, List<int> body) async {
    TriggerSpec? spec;
    for (final candidate in _specs) {
      if (candidate.id == id) {
        spec = candidate;
        break;
      }
    }
    // The cubit's own `enabled` gate reads runtime status that is not populated
    // until the trigger is registered (M9 Step 6), so honor the loaded spec's
    // flag here: a disabled trigger must not start a run.
    if (spec?.enabled == false) {
      return WebhookDelivery.disabled;
    }
    final event = TriggerEvent(
      'wh:${DateTime.now().microsecondsSinceEpoch}',
      0,
    );
    final next = await _cubit.handle(
      event,
      triggerId: id,
      profile: spec!.profile,
      input: utf8.decode(body, allowMalformed: true),
    );
    return next != null ? WebhookDelivery.started : WebhookDelivery.dropped;
  }
}

/// The real [TriggerResourcePort] over [TriggersCubit], the loaded specs, and
/// the trigger store (docs/spec/api.md, section 16.3; docs/plan/M9.md Step 6).
///
/// [listTriggers] reports each loaded spec's profile and the cubit's runtime
/// status (`enabled`, `lastFired`), joined with the persisted `nextFire` from
/// the store. Two flags gate a trigger, and both must be true for it to fire:
/// the spec's config `enabled` is the source of truth (the scheduler skips a
/// spec whose `enabled` is false, and the webhook refuses one), and the cubit's
/// runtime `enabled` flag is an additional gate the daemon seeds from the spec
/// at startup and a `PATCH` toggles. Because the scheduler and webhook still
/// read `spec.enabled` directly, a `PATCH {enabled:true}` cannot re-enable a
/// trigger the configuration disabled: the runtime flag flips, but the spec
/// keeps the trigger off. [setTriggerEnabled] flips the runtime flag through the
/// cubit (which publishes [TriggerStateChanged] on [StateTopic.triggers]) and
/// returns the new view, or [TriggerNotFound] when the id is not a loaded
/// trigger.
final class _TriggersResource implements TriggerResourcePort {
  new(this._cubit, this._specs, this._store, this._publisher);
  final TriggersCubit _cubit;
  final List<TriggerSpec> _specs;
  final TriggerStorePort _store;
  final StatePublisher _publisher;

  @override
  Future<List<TriggerView>> listTriggers() async {
    final records = await _store.all();
    final views = <TriggerView>[];
    for (final spec in _specs) {
      final status = _cubit.state.triggers[spec.id];
      final record = records[spec.id];
      views.add(
        TriggerView(
          id: spec.id,
          profile: spec.profile,
          enabled: status?.enabled ?? spec.enabled,
          lastFired: status?.lastFired ?? record?.lastFired,
          nextFire: record?.nextFire,
        ),
      );
    }
    return views;
  }

  @override
  Future<TriggerActionResult> setTriggerEnabled(String id, bool enabled) async {
    if (!_specs.any((spec) => spec.id == id)) {
      return const TriggerNotFound();
    }
    // Register on first touch so an id loaded but not yet registered still
    // flips; `register` seeds the flag from the spec, then `setEnabled` makes
    // the runtime flag authoritative.
    _cubit.register(id);
    _cubit.setEnabled(id, enabled);
    _publisher.publish(
      StateTopic.triggers,
      TriggerStateChanged(
        at: DateTime.now().toUtc(),
        triggerId: id,
        enabled: enabled,
      ),
    );
    final status = _cubit.state.triggers[id];
    final record = await _store.read(id);
    final spec = _specs.firstWhere((candidate) => candidate.id == id);
    return TriggerActionApplied(
      TriggerView(
        id: id,
        profile: spec.profile,
        enabled: status?.enabled ?? enabled,
        lastFired: status?.lastFired ?? record?.lastFired,
        nextFire: record?.nextFire,
      ),
    );
  }
}

/// The real [ApprovalResourcePort] over [ApprovalsBloc]
/// (docs/spec/api.md, section 16.3).
///
/// `pendingApprovals` reads the bloc's current pending map;
/// `decideApproval` delivers the decision through the shared
/// [ApprovalDecisionSink] so a run blocked in `waitingApproval` resumes, and
/// mirrors it into the bloc for clients. The first decision wins because the
/// sink reports [ApprovalDecisionSinkOutcome.alreadyDecided] for a second
/// answer, which the route maps to a `409`.
final class _ApprovalsResource implements ApprovalResourcePort {
  new(this._bloc, this._sink);
  final ApprovalsBloc _bloc;
  final ApprovalDecisionSink _sink;

  @override
  Future<List<ApprovalRequestView>> pendingApprovals() async => [
    for (final approval in _bloc.state.pending.values)
      ApprovalRequestView(
        id: approval.id.value,
        runId: approval.runId.value,
        tool: approval.tool,
        input: approval.input,
        deadline: approval.deadline,
      ),
  ];

  @override
  Future<ApprovalDecisionResult> decideApproval(
    String id,
    bool approved,
  ) async {
    final approvalId = ApprovalId(id);
    switch (_sink.decide(approvalId, approved)) {
      case ApprovalDecisionSinkOutcome.applied:
        _bloc.add(ApprovalDecidedEvent(approvalId, granted: approved));
        return ApprovalDecided(
          ApprovalDecisionView(id: id, approved: approved),
        );
      case ApprovalDecisionSinkOutcome.alreadyDecided:
        return const ApprovalConflict();
      case ApprovalDecisionSinkOutcome.unknown:
        return const ApprovalNotFound();
    }
  }
}

/// The real [ExtensionResourcePort] over [ExtensionsBloc]
/// (docs/spec/api.md, section 16.3; M5 Step 16).
///
/// [listExtensions] reads the registry. [loadExtension] resolves the module at
/// `<data>/extensions/<id>.aot`, rejects an id that is already loaded, draining
/// or crashed, and adds a [ExtensionLoadRequestedEvent] so the bloc spawns,
/// verifies, and registers it. A `stopped` id may load again: unloading leaves
/// the last lifecycle in the registry for diagnostics, so reloading is a fresh
/// spawn rather than a duplicate.
/// [unloadExtension] adds an [ExtensionUnloadRequestedEvent] so the bloc drains
/// it to `stopped`. The action is applied to the bloc asynchronously, so the
/// returned view reflects the intended state; a concurrent `GET /v1/extensions`
/// reports the settled state.
final class ExtensionsResource implements ExtensionResourcePort {
  new(this._bloc, this._paths);
  final ExtensionsBloc _bloc;
  final HomePaths _paths;

  @override
  Future<List<ExtensionView>> listExtensions() async => [
    for (final entry in _bloc.state.registry.entries)
      ExtensionView(id: entry.key, state: entry.value.name),
  ];

  @override
  Future<ExtensionActionResult> loadExtension(String id) async {
    final ExtensionLifecycle? lifecycle = _bloc.state.registry[id];
    if (lifecycle != null && lifecycle != ExtensionLifecycle.stopped) {
      return const ExtensionActionRejected();
    }
    final module = File('${_paths.data}/extensions/$id.aot');
    if (!module.existsSync()) {
      return const ExtensionUnavailable();
    }
    // The transport verifies the sidecar and module bytes before spawning, so
    // a missing or invalid sidecar rejects the module without running it; the
    // route does not duplicate that check.
    //
    // The URI must be absolute: a relative `ALTERIONE_HOME` would otherwise
    // resolve against `bundle/bin/` in `Isolate.spawnUri` instead of `<data>`
    // (the installer does the same in `ExtensionInstaller.install`).
    _bloc.add(
      ExtensionLoadRequestedEvent(extensionId: id, uri: module.absolute.uri),
    );
    return ExtensionActionApplied(ExtensionView(id: id, state: 'loaded'));
  }

  @override
  Future<ExtensionActionResult> unloadExtension(String id) async {
    if (!_bloc.state.registry.containsKey(id)) {
      return const ExtensionUnavailable();
    }
    _bloc.add(ExtensionUnloadRequestedEvent(id));
    return ExtensionActionApplied(ExtensionView(id: id, state: 'stopped'));
  }
}

/// The real [DoctorResourcePort] over the daemon's configuration, extension
/// registry, provider, and manifest verifier (docs/spec/clients-cli.md,
/// section 19; M4 Step 14, M5 Step 16).
///
/// It reports the facts only the core knows: the configuration loaded (a
/// `ConfigurationException` would have stopped the daemon at `load`), the
/// registered extensions' signatures (re-verified through the wired
/// [ManifestVerifier], or `skipped` when none is wired), the registered
/// providers, the `llama-server` built-in tools list (proxied from the provider
/// `base_url`), and the `distribution.yaml` match (a build-time artifact the
/// running binary does not carry yet, so it is `skipped`). TLS and
/// token-strength checks are M4b.
final class _DoctorResource implements DoctorResourcePort {
  new({
    required this.config,
    required this.registry,
    required this.extensions,
    required this.verifier,
    required this.trust,
    required this.rejected,
    required this.fetch,
  });
  final DaemonConfig config;
  final ProviderRegistry registry;
  final ExtensionsBloc extensions;
  final ManifestVerifier? verifier;
  final ExtensionTrustFacts trust;
  final List<({String id, String reason})> rejected;
  final ToolsFetcher fetch;

  @override
  Future<DoctorReport> report(DeviceToken token) async {
    final checks = <DoctorCheck>[
      DoctorCheck(
        name: 'configuration',
        status: DoctorStatus.ok,
        detail: 'configuration loaded (mode: ${config.mode})',
      ),
      await checkExtensionTrust(trust: trust),
      await checkExtensionSignatures(
        modules: [
          for (final module in extensions.loadedModules)
            ExtensionModuleRef(id: module.id, uri: module.uri),
        ],
        verifier: verifier,
        rejected: rejected,
      ),
      _providerCheck(),
      await checkLlamaServerTools(baseUrl: _providerBaseUrl(), fetch: fetch),
      await checkDistribution(running: null, declared: null),
    ];
    return DoctorReport(
      checks: checks,
      scopes: <String>[for (final scope in token.scopes) scope.wire],
    );
  }

  DoctorCheck _providerCheck() {
    final kinds = registry.kinds.toList();
    if (kinds.isEmpty) {
      return const DoctorCheck(
        name: 'providers',
        status: DoctorStatus.skipped,
        detail: 'no model provider registered',
      );
    }
    return DoctorCheck(
      name: 'providers',
      status: DoctorStatus.ok,
      detail: 'providers: ${kinds.join(', ')}',
    );
  }

  /// The first configured `models` entry's `base_url`, or `null`.
  String? _providerBaseUrl() {
    final models = config.models;
    if (models.isEmpty) return null;
    return models.values.first.baseUrl;
  }
}

/// The trust-anchor facts `_DoctorResource` projects from the installer.
ExtensionTrustFacts _trustFacts(ExtensionInstaller installer) {
  final status = installer.status;
  return ExtensionTrustFacts(
    trustFilePath: installer.trustFilePath,
    filePresent: status.state != ExtensionTrustState.notConfigured,
    activeKeyIds: status.activeKeyIds,
    revokedKeyCount: status.revokedKeyCount,
    invalidReason: status.state == ExtensionTrustState.invalid
        ? status.detail
        : null,
  );
}

/// The default [ToolsFetcher]: a one-shot `dart:io` `GET` (docs/spec/providers.md,
/// section 12.3). The core does not depend on `package:http`, so the proxy uses
/// `dart:io` directly.
Future<({int status, String body})> _defaultToolsFetch(Uri url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: body);
  } finally {
    client.close();
  }
}

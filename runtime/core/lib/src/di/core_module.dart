// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:injectable/injectable.dart';

import '../application/agent/agent_config.dart';
import '../application/agent/agent_defaults.dart';
import '../application/agent/agent_deps.dart';
import '../application/agent/approval_service.dart';
import '../application/agent/composite_tool_registry.dart';
import '../application/agent/context_builder.dart';
import '../application/agent/daily_spend_ledger.dart';
import '../application/agent/extension_tool_registry.dart';
import '../application/agent/skill_load_tool.dart';
import '../application/agent/tool_set.dart';
import '../application/approval/approval_decision_sink.dart';
import '../application/approvals_bloc.dart';
import '../application/extensions_bloc.dart';
import '../application/host_api.dart';
import '../application/memory_backend_registry.dart';
import '../application/run_service.dart';
import '../application/skill_registry.dart';
import '../application/state_publisher.dart';
import '../domain/checkpoint.dart';
import '../domain/ids.dart';
import '../domain/messages.dart';
import '../domain/policy.dart';
import '../domain/ports/extension_transport.dart';
import '../domain/ports/journal_port.dart';
import '../domain/ports/llm_port.dart';
import '../domain/ports/manifest_verifier.dart';
import '../domain/ports/skill_parser.dart';
import '../domain/ports/transcript_port.dart';
import '../domain/ports/trigger_rejection_store_port.dart';
import '../domain/ports/trigger_run_starter_port.dart';
import '../domain/ports/trigger_store_port.dart';
import '../domain/run.dart';
import '../domain/transcript.dart';
import '../domain/trigger.dart';
import '../infrastructure/journal/hive_transcript_store.dart';
import '../infrastructure/skill/skill_md_parser.dart';
import 'provider_registry.dart';
import 'runtime_config.dart';

/// Third-party registrations for the core container
/// (docs/spec/domain.md, section 8.10).
@module
abstract class CoreModule {
  /// The mutable configuration a profile is installed into.
  ///
  /// Registered first so the two getters below read the profile that
  /// `registerProfile` installed, not a default frozen at startup.
  @lazySingleton
  RuntimeConfig get runtimeConfig => RuntimeConfig();

  /// The mutable registry of the model providers available to this process.
  @lazySingleton
  ProviderRegistry get providerRegistry => ProviderRegistry();

  /// The single decision point for tool execution.
  ///
  /// Fail-closed until `registerProfile` installs a profile: no profile rules
  /// and no interactive channel mean every tool call is denied.
  @lazySingleton
  PolicyGate policyGate(RuntimeConfig config) => config.policy;

  /// Per-profile risk overrides; none are configured until `registerProfile`.
  ///
  /// Fail-closed: without a profile, no risk is configured and every tool
  /// keeps its declared risk, which the fail-closed [policyGate] denies.
  @lazySingleton
  AgentConfig agentConfig(RuntimeConfig config) => config.agentConfig;

  /// Owner decisions for `ask`; there is no channel to ask through yet.
  @lazySingleton
  ApprovalService get approvalService => const DenyAllApprovals();

  /// Starting conversation; renders the installed profile's `.prompt` file
  /// from the configuration `prompts/` directory when one is installed, and
  /// falls back to the prompt plus the approved-skills listing otherwise
  /// (docs/spec/prompts-config.md, sections 13–14).
  @lazySingleton
  ContextBuilder contextBuilder(SkillRegistry skills, RuntimeConfig config) =>
      PromptContextBuilder(
        skills: skills,
        profileReader: () => config.profile,
        promptDirectory: config.promptDirectory,
        onWarning: config.promptWarning ?? logPromptWarning,
      );

  /// Loaded tools: the built-in `skill.load` tool plus the loaded extensions
  /// (docs/spec/extensions.md, section 11.5; M5 Step 15). Empty of extension
  /// tools until an extension is loaded, matching [EmptyToolRegistry];
  /// `skill.load` is always present and refuses while no skill is approved.
  @lazySingleton
  ToolRegistry toolRegistry(ExtensionsBloc extensions, SkillRegistry skills) =>
      CompositeToolRegistry([
        ExtensionToolRegistry(extensions),
        SkillToolRegistry(skills),
      ]);

  /// The owner-approved skills (M5 Step 15). Empty until the composition root
  /// parses the shipped `SKILL.md` files and registers the approved ones; the
  /// fail-closed default exposes no skill to the prompt or `skill.load`.
  @lazySingleton
  SkillRegistry skillRegistry() => SkillRegistry();

  /// Parses `SKILL.md` frontmatter and body (M5 Step 15, T10).
  @lazySingleton
  SkillParser skillParser() => const SkillMdParser();

  /// The memory backends provided by extensions
  /// (docs/spec/extensions.md, section 11.6; docs/plan/M5.md Step 14).
  ///
  /// Built-in and loaded extensions both register through this same registry;
  /// [MemoryPort] resolution delegates to it. Empty (fail-closed) until an
  /// extension declares `provides.memoryBackend` and the composition root
  /// resolves its handle. The encryption key a backend needs is supplied by the
  /// host/secret store, never by the registry or the extension
  /// (docs/spec/storage.md §15.4).
  @lazySingleton
  MemoryBackendRegistry memoryBackendRegistry() => MemoryBackendRegistry();

  /// The extension registry (docs/spec/extensions.md, section 11.3). Built
  /// here so the optional restart knobs keep their defaults; injectable cannot
  /// supply the `int`/`Duration` defaults of the primary constructor.
  ///
  /// [approvals] reads the owner approval of each loaded extension (M5 Step 9);
  /// the default is fail-closed (default deny) until the composition root
  /// installs a `dart:io`-backed [ApprovalLoader]. [publisher] carries each
  /// lifecycle transition to the `extensions` topic (M8 Step 10).
  ///
  /// [config] is read through a closure, not captured, so the bloc can be built
  /// before or after `registerProfile`; a lowering `tool_risks` rule rejects a
  /// loaded extension at spawn time (section 14.3).
  @lazySingleton
  ExtensionsBloc extensionsBloc(
    ExtensionTransport transport,
    ApprovalReader approvals,
    StatePublisher publisher,
    RuntimeConfig config,
  ) => ExtensionsBloc(
    transport: transport,
    approvals: approvals,
    publisher: publisher,
    profileReader: () => config.profile,
  );

  /// Reads the owner approval of a loaded extension from `extensions/<id>.yaml`
  /// (docs/spec/extensions.md, section 11.4; M5 Step 9). Fail-closed until the
  /// composition root installs a `dart:io`-backed loader over the configured
  /// `extensions/` directory: the default denies every permission, topic, and
  /// skill.
  @lazySingleton
  ApprovalReader get approvalReader => const _DenyAllApprovals();

  /// Spawns extension modules; fail-closed until an infrastructure transport
  /// is installed (docs/spec/extensions.md, section 11.3).
  @lazySingleton
  ExtensionTransport get extensionTransport =>
      const _FailClosedExtensionTransport();

  /// Verifies a loaded module's manifest; fail-closed until the composition
  /// root installs a signing-backed implementation (docs/spec/extensions.md,
  /// section 11.4). Core must not import `tools/signing`, so the default
  /// rejects every module.
  @lazySingleton
  ManifestVerifier get manifestVerifier => const _RejectAllManifests();

  /// The transcript, artifact, and checkpoint store (ADR-0029). Fail-closed
  /// until `registerJournal` installs the Hive-backed store: a run built
  /// without it records no transcript, which is the documented behaviour for a
  /// chat run or a test.
  @lazySingleton
  TranscriptPort transcriptPort() => const _FailClosedTranscriptPort();

  /// The daemon-wide daily token spending ledger (docs/spec/task-mode.md,
  /// section 29.5). Fail-closed default: unlimited until the composition root
  /// installs the configured `daily.max_tokens` through
  /// `registerDailySpendLimit`.
  @lazySingleton
  DailySpendLedger dailySpendLedger() => DailySpendLedger(limit: null);

  /// The trigger last-fire/next-fire store (docs/spikes/m9-triggers-services.md,
  /// decision 1). Fail-closed until `registerTriggerStore` installs the
  /// Hive-backed box: a scheduler built without it persists nothing.
  @lazySingleton
  TriggerStorePort triggerStorePort() => const _FailClosedTriggerStore();

  /// The durable trigger rejection log (docs/spec/storage.md, section 15.1;
  /// ADR-0047). Fail-closed until `registerTriggerStore` installs the
  /// Hive-backed box: a cubit built without it keeps the log in memory only.
  @lazySingleton
  TriggerRejectionStorePort triggerRejectionStorePort() =>
      const _FailClosedTriggerRejectionStore();

  /// Starts a run on behalf of a trigger (docs/plan/M9.md Step 3). Fail-closed
  /// until the composition root installs the registry-backed starter: a
  /// scheduler built without it starts no run.
  @lazySingleton
  TriggerRunStarterPort triggerRunStarter() =>
      const _FailClosedTriggerRunStarter();

  /// The factory that hands out the agent loop's collaborators per run
  /// (docs/adr/0012-model-call-journaling.md).
  ///
  /// Lazy on purpose: resolving this without a registered `LlmPort` (providers
  /// arrive in M3) fails at resolution time, not at startup.
  @lazySingleton
  AgentDepsFactory agentDepsFactory(
    LlmPort llm,
    ToolRegistry registry,
    JournalPort journal,
    PolicyGate policy,
    ApprovalService approvals,
    AgentConfig config,
    ContextBuilder context,
    TranscriptPort transcript,
    DailySpendLedger daily,
    RuntimeConfig runtime,
  ) => AgentDepsFactory(
    llm,
    registry,
    journal,
    policy,
    approvals,
    config,
    context,
    transcript,
    daily: daily,
    contextWindowTokens: runtime.llmContextTokens,
    callTimeout: runtime.llmCallTimeout,
    retryAttempts: runtime.llmRetryAttempts,
    redactionSecrets: runtime.llmRedactionSecrets,
  );

  /// The shared delivery point for an owner's approval decision
  /// (docs/plan/M9.md Step 7): the run bridge registers a pending ask and the
  /// HTTP resource delivers the decision through it.
  @lazySingleton
  ApprovalDecisionSink approvalDecisionSink() => ApprovalDecisionSink();

  /// The service that binds a run to its [RunBloc] and publishes the
  /// resulting events (docs/spec/domain.md, sections 8.10 and 8.11).
  ///
  /// Lazy on purpose: it resolves the agent-loop factory, which resolves an
  /// `LlmPort` (providers arrive in M3), so building it fails at resolution
  /// time, not at startup.
  @lazySingleton
  RunService runService(
    AgentDepsFactory deps,
    StatePublisher publisher,
    ApprovalsBloc approvalsBloc,
    ApprovalDecisionSink decisionSink,
  ) => RunService(
    deps: deps,
    publisher: publisher,
    approvalsBloc: approvalsBloc,
    decisionSink: decisionSink,
  );
}

/// Fail-closed [ExtensionTransport]: every spawn is rejected until an
/// infrastructure transport is registered (docs/spec/extensions.md,
/// section 11.3).
final class _FailClosedExtensionTransport implements ExtensionTransport {
  const new();

  @override
  Future<LoadedExtension> spawn({
    required Uri uri,
    required Duration handshakeTimeout,
    Map<String, Object?> configBlocks = const {},
  }) => Future.error(
    const ExtensionRejected('no extension transport configured'),
  );
}

/// Fail-closed [ManifestVerifier]: every module is rejected until the
/// composition root registers a signing-backed verifier
/// (docs/spec/extensions.md, section 11.4).
final class _RejectAllManifests implements ManifestVerifier {
  const new();

  @override
  Future<ExtensionManifest> verify(Uri module) =>
      Future.error(const ExtensionRejected('no manifest verifier configured'));
}

/// Fail-closed [ApprovalReader]: every extension gets [EffectiveApproval.none]
/// until the composition root installs a `dart:io`-backed loader over the
/// configured `extensions/` directory (docs/spec/extensions.md, section 11.4).
final class _DenyAllApprovals implements ApprovalReader {
  const new();

  @override
  EffectiveApproval read(ExtensionManifest manifest) =>
      EffectiveApproval.none();
}

/// Fail-closed [TranscriptPort]: every method throws until `registerJournal`
/// installs the Hive-backed store (ADR-0029). A run built without a real store
/// records no transcript, which is the documented behaviour for a chat run or
/// a test.
final class _FailClosedTranscriptPort implements TranscriptPort {
  const new();

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) => Future.error(StateError('no transcript store configured'));

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) =>
      Future.error(StateError('no transcript store configured'));

  @override
  Future<ArtifactRef> putArtifact(List<int> content) =>
      Future.error(StateError('no transcript store configured'));

  @override
  Future<List<int>?> readArtifact(ArtifactRef ref) =>
      Future.error(StateError('no transcript store configured'));

  @override
  Future<String> hashContent(List<int> content) =>
      Future.error(StateError('no transcript store configured'));

  @override
  int get oversizeThresholdBytes =>
      HiveTranscriptStore.defaultOversizeThresholdBytes;

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) =>
      Future.error(StateError('no transcript store configured'));

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) =>
      Future.error(StateError('no transcript store configured'));

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) =>
      Future.error(StateError('no transcript store configured'));
}

/// Fail-closed [TriggerStorePort]: every method throws until
/// `registerTriggerStore` installs the Hive-backed box
/// (docs/spikes/m9-triggers-services.md, decision 1). A scheduler built without
/// a real store persists nothing.
final class _FailClosedTriggerStore implements TriggerStorePort {
  const new();

  @override
  Future<TriggerFireRecord?> read(String id) =>
      Future.error(StateError('no trigger store configured'));

  @override
  Future<void> write(String id, {DateTime? lastFired, DateTime? nextFire}) =>
      Future.error(StateError('no trigger store configured'));

  @override
  Future<Map<String, TriggerFireRecord>> all() =>
      Future.error(StateError('no trigger store configured'));
}

/// Fail-closed [TriggerRejectionStorePort]: every method throws until
/// `registerTriggerStore` installs the Hive-backed box (ADR-0047). The cubit
/// swallows the failure, so a container built without a real store keeps the
/// rejection log in memory and persists nothing.
final class _FailClosedTriggerRejectionStore
    implements TriggerRejectionStorePort {
  const new();

  @override
  Future<void> append(TriggerRejection rejection) =>
      Future.error(StateError('no trigger rejection store configured'));

  @override
  Future<List<TriggerRejection>> recent({
    int limit = TriggerRejectionStorePort.retention,
  }) => Future.error(StateError('no trigger rejection store configured'));

  @override
  Future<List<TriggerRejection>> forTrigger(
    String id, {
    int limit = TriggerRejectionStorePort.retention,
  }) => Future.error(StateError('no trigger rejection store configured'));
}

/// Fail-closed [TriggerRunStarterPort]: every start throws until the
/// composition root installs the registry-backed starter
/// (docs/plan/M9.md Step 3). A scheduler built without it starts no run.
final class _FailClosedTriggerRunStarter implements TriggerRunStarterPort {
  const new();

  @override
  Future<void> start({
    required String triggerId,
    required String profile,
    required String input,
    required RunMode mode,
  }) => Future.error(StateError('no trigger run starter configured'));
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_provider_api/alteri_one_provider_api.dart';
import 'package:get_it/get_it.dart';
import 'package:injectable/injectable.dart';

import '../application/agent/agent_defaults.dart';
import '../application/agent/approval_service.dart';
import '../application/agent/daily_spend_ledger.dart';
import '../application/approval/approval_channel.dart';
import '../application/approval/channel_approval_service.dart';
import '../application/bloc_defaults.dart';
import '../application/host_api.dart';
import '../domain/ports/extension_transport.dart';
import '../domain/ports/journal_port.dart';
import '../domain/ports/manifest_verifier.dart';
import '../domain/ports/transcript_port.dart';
import '../domain/ports/trigger_rejection_store_port.dart';
import '../domain/ports/trigger_run_starter_port.dart';
import '../domain/ports/trigger_store_port.dart';
import '../domain/profile.dart';
import '../infrastructure/journal/hive_journal.dart';
import '../infrastructure/journal/hive_trigger_rejection_store.dart';
import '../infrastructure/journal/hive_trigger_store.dart';
import 'injection.config.dart';
import 'provider_registry.dart';
import 'runtime_config.dart';

/// The core's container. Ports (`LlmPort`, `JournalPort`, `MemoryPort`) are
/// registered by infrastructure and providers when those land.
final getIt = GetIt.instance;

/// Initializes the core container for [environment]
/// (`dev`, `prod`, or `test`).
///
/// Synchronous and free of I/O: it never reads the home directory. Components
/// that need a path (the journal) are registered separately.
@InjectableInit()
void configureCore({required String environment}) {
  // Configured exactly once, before any bloc is created
  // (docs/spec/domain.md, section 8.10, rules 3–4).
  applyBlocDefaults();
  getIt.init(environment: environment);
}

/// Opens a Hive-backed journal under [directory] and registers it as both the
/// concrete [HiveJournal] and the [JournalPort], plus a [TranscriptPort] over
/// the same transcript store (ADR-0029).
///
/// Throws a [StateError] when the [HiveJournal] or the [JournalPort] is
/// already registered. Both checks happen before any box is opened, so a
/// partially registered container does not leak open boxes. The fail-closed
/// [TranscriptPort] default installed by [configureCore] is replaced with the
/// real store; a lazy singleton that was never resolved is replaced silently,
/// and one already built is unregistered and rebuilt, so the fail-closed store
/// cannot survive.
///
/// The caller owns the journal's lifetime: the daemon entry point closes it
/// when it shuts down (M4). [configureCore] stays synchronous and does not
/// touch the home directory; choosing [directory] is the caller's job.
Future<void> registerJournal({required String directory}) async {
  if (getIt.isRegistered<HiveJournal>() || getIt.isRegistered<JournalPort>()) {
    throw StateError('A journal is already registered');
  }
  final journal = await HiveJournal.open(directory);
  // ignore: discarded_futures
  await getIt.unregister<TranscriptPort>();
  getIt
    ..registerSingleton<HiveJournal>(journal)
    ..registerSingleton<JournalPort>(journal)
    ..registerSingleton<TranscriptPort>(journal.transcriptStore);
}

/// Opens a Hive-backed trigger store under [directory] and registers it as both
/// the concrete [HiveTriggerStore] and the [TriggerStorePort], plus the
/// rejection log as [HiveTriggerRejectionStore] / [TriggerRejectionStorePort]
/// (docs/spikes/m9-triggers-services.md, decision 1; ADR-0047).
///
/// The `triggers` and `rejections` boxes open next to the journal's, with the
/// same `Hive.openBox` / `flush()` durability (section 15.1). Throws a
/// [StateError] when a real [HiveTriggerStore] is already registered; the check
/// happens before any box is opened, so a partially registered container does
/// not leak open boxes. The fail-closed [TriggerStorePort] and
/// [TriggerRejectionStorePort] defaults installed by [configureCore] are
/// replaced with the real stores, the same way [registerJournal] replaces the
/// fail-closed [TranscriptPort]. The caller owns the stores' lifetime: the
/// daemon closes them during shutdown (M4, step 6).
Future<void> registerTriggerStore({required String directory}) async {
  if (getIt.isRegistered<HiveTriggerStore>() ||
      getIt.isRegistered<HiveTriggerRejectionStore>()) {
    throw StateError('A trigger store is already registered');
  }
  final store = await HiveTriggerStore.open(directory);
  final HiveTriggerRejectionStore rejections;
  try {
    rejections = await HiveTriggerRejectionStore.open(directory);
  } on Object {
    // Neither box may outlive a half-finished registration.
    await store.close();
    rethrow;
  }
  // Replace the fail-closed defaults registered by `configureCore`.
  if (getIt.isRegistered<TriggerStorePort>()) {
    // ignore: discarded_futures
    await getIt.unregister<TriggerStorePort>();
  }
  if (getIt.isRegistered<TriggerRejectionStorePort>()) {
    // ignore: discarded_futures
    await getIt.unregister<TriggerRejectionStorePort>();
  }
  getIt
    ..registerSingleton<HiveTriggerStore>(store)
    ..registerSingleton<TriggerStorePort>(store)
    ..registerSingleton<HiveTriggerRejectionStore>(rejections)
    ..registerSingleton<TriggerRejectionStorePort>(rejections);
}

/// Replaces the fail-closed [TriggerRunStarterPort] default with [starter], the
/// daemon's adapter over the run registry (docs/plan/M9.md Step 3).
///
/// A lazy singleton that was never resolved is replaced silently; one already
/// built is unregistered and rebuilt, so the fail-closed starter cannot
/// survive.
Future<void> registerTriggerRunStarter(TriggerRunStarterPort starter) async {
  // ignore: discarded_futures
  await getIt.unregister<TriggerRunStarterPort>();
  getIt.registerSingleton<TriggerRunStarterPort>(starter);
}

/// Installs the real extension signing and approval ports
/// (docs/spec/extensions.md, section 11.4; issue #220).
///
/// Replaces the fail-closed [ManifestVerifier] and [ApprovalReader] defaults of
/// [configureCore] with [verifier] and [approvals]. The ports are replaced with
/// the same unregister/re-register idiom as [registerJournal]: a lazy singleton
/// that was never resolved is replaced silently, and one already built is
/// unregistered first, so a fail-closed default cannot survive. Call this
/// before the first `ExtensionsBloc` is resolved, because the bloc captures the
/// transport and its approval reader at build time.
///
/// Throws a [StateError] when extension signing is already registered.
Future<void> registerExtensionSigning({
  required ManifestVerifier verifier,
  required ApprovalReader approvals,
}) async {
  if (getIt.isRegistered<_ExtensionSigningInstalled>()) {
    throw StateError('Extension signing is already registered');
  }
  if (getIt.isRegistered<ManifestVerifier>()) {
    // ignore: discarded_futures
    await getIt.unregister<ManifestVerifier>();
  }
  if (getIt.isRegistered<ApprovalReader>()) {
    // ignore: discarded_futures
    await getIt.unregister<ApprovalReader>();
  }
  getIt
    ..registerSingleton<ManifestVerifier>(verifier)
    ..registerSingleton<ApprovalReader>(approvals)
    ..registerSingleton<_ExtensionSigningInstalled>(
      const _ExtensionSigningInstalled(),
    );
}

/// Replaces the fail-closed [ExtensionTransport] default with [transport], the
/// daemon's `Isolate.spawnUri` transport (docs/spec/extensions.md, section
/// 11.3).
///
/// A lazy singleton that was never resolved is replaced silently; one already
/// built is unregistered and rebuilt, so the fail-closed transport cannot
/// survive. Call this before the first `ExtensionsBloc` is resolved.
void registerExtensionTransport(ExtensionTransport transport) {
  if (getIt.isRegistered<ExtensionTransport>()) {
    // ignore: discarded_futures
    getIt.unregister<ExtensionTransport>();
  }
  getIt.registerSingleton<ExtensionTransport>(transport);
}

/// Installs [profile] as the active configuration of the container.
///
/// Replaces the fail-closed defaults of [configureCore] with
/// `PolicyGate(profile.riskRules, channel != null)` and
/// `ProfileAgentConfig(profile)`.
///
/// The channel is the only source of interactivity: `hasInteractiveChannel` is
/// derived from it, never accepted from the caller, so a policy that answers
/// `ask` can never reach an approval service that cannot prompt the owner.
/// When [channel] is given, the container's [ApprovalService] becomes a
/// [ChannelApprovalService] and `PolicyGate` may answer `ask`; an `ask` rule
/// can reach the owner. When it is absent, the deliberate fail-closed default
/// stays: `DenyAllApprovals` refuses every request and `PolicyGate` is
/// installed with `hasInteractiveChannel: false`, so an `ask` rule denies
/// instead of reaching an approval service that would silently refuse.
///
/// The daemon always passes a channel: with no caller-supplied one it builds
/// the `ApiApprovalChannel` over the shared `ApprovalDecisionSink`, so `ask`
/// waits for `POST /v1/approvals/{id}`
/// (docs/adr/0045-api-approval-transport.md). The fail-closed branch below is
/// for a caller that predates that wiring (for example a test building the
/// container directly).
///
/// Throws a [StateError] when a profile is already installed. Call this after
/// [configureCore] and before `AgentDepsFactory` or `RunService` is first
/// resolved: both capture the policy and the agent config they read from
/// [RuntimeConfig] when they are built.
void registerProfile({required Profile profile, ApprovalChannel? channel}) {
  final config = getIt<RuntimeConfig>();
  if (config.profile != null) {
    throw StateError('A profile is already registered');
  }
  // Interactivity is the channel: no channel, no way to ask the owner, so the
  // gate must deny an `ask` rule instead of leaving it to a DenyAllApprovals
  // that would refuse without a prompt.
  config.install(profile, hasInteractiveChannel: channel != null);
  if (channel == null) return;
  // Replace the fail-closed default registered by `configureCore`. A lazy
  // singleton that was never resolved is replaced silently; one that was
  // already built is unregistered and rebuilt, so the old instance cannot
  // survive.
  // ignore: discarded_futures
  getIt.unregister<ApprovalService>();
  getIt.registerLazySingleton<ApprovalService>(
    () => ChannelApprovalService(channel: channel),
  );
}

/// Registers the provider plugins available to this process.
///
/// The providers are validated before any is stored, so a rejected call leaves
/// the container's [ProviderRegistry] exactly as it was (all-or-nothing).
///
/// Throws a [StateError] when two of [providers] share a [ModelProvider.kind],
/// or when a kind is already registered.
void registerProviders(Iterable<ModelProvider> providers) {
  getIt<ProviderRegistry>().registerAll(providers);
}

/// Registers a ready [LlmPort] as the container's model port.
///
/// The providers themselves are registered through [registerProviders]; this
/// binds the one port the core resolves `AgentDepsFactory` against. Call it
/// after [registerProviders] and before `RunService` is first resolved.
///
/// Throws a [StateError] if an [LlmPort] is already registered.
void registerLlmPort(LlmPort port) {
  if (getIt.isRegistered<LlmPort>()) {
    throw StateError('An LlmPort is already registered');
  }
  getIt.registerSingleton<LlmPort>(port);
}

/// Installs the daemon-wide daily token spending limit
/// (docs/spec/task-mode.md, section 29.5).
///
/// Replaces the fail-closed unlimited default registered by [configureCore]
/// with a [DailySpendLedger] over [limit] tokens per day. Call it after
/// [configureCore] and before `AgentDepsFactory` or `RunService` is first
/// resolved, so the factory captures the configured ledger. A `null` [limit]
/// leaves the limit unset (unlimited).
void registerDailySpendLimit(int? limit) {
  // A lazy singleton that was never resolved is replaced silently; one already
  // built is unregistered and rebuilt, so the unlimited default cannot survive.
  // ignore: discarded_futures
  getIt.unregister<DailySpendLedger>();
  getIt.registerLazySingleton<DailySpendLedger>(
    () => DailySpendLedger(limit: limit),
  );
}

/// Records the provider-reported context window used by context compaction
/// (docs/spec/storage.md, section 15.7; ADR-0031).
///
/// Installs the value on the container's [RuntimeConfig] before
/// `AgentDepsFactory` is first resolved, so every run the factory hands out
/// carries the same window. A `null` [tokens] turns compaction off, the
/// fail-safe default when the provider reports no window. Call it after
/// [configureCore].
void registerLlmContextWindow(int? tokens) {
  getIt<RuntimeConfig>().setLlmContextTokens(tokens);
}

/// Installs the provider decorator settings of the active `models` entry
/// (docs/adr/0051-provider-decorator-chain.md).
///
/// The values reach `AgentDepsFactory` when it is first resolved, so call it
/// after [configureCore] and before `RunService` is resolved. A `null`
/// [callTimeout], `0` [retryAttempts], and an empty [redactionSecrets] keep
/// today's behaviour: the provider's own timeout is the only guard, one call
/// is made, and no configured secret exists.
void registerLlmTuning({
  Duration? callTimeout,
  int retryAttempts = 0,
  Iterable<String> redactionSecrets = const <String>[],
}) {
  getIt<RuntimeConfig>().setLlmTuning(
    callTimeout: callTimeout,
    retryAttempts: retryAttempts,
    redactionSecrets: redactionSecrets,
  );
}

/// Installs the configuration `prompts/` directory the context builder reads
/// the profile's `.prompt` file from (docs/spec/prompts-config.md, sections 13
/// and 14.1).
///
/// Call it after [configureCore] and before `RunService` is first resolved. A
/// `null` directory keeps the built-in context fallback, so a bad or absent
/// prompt file never fails a run.
void registerPromptDirectory(String? directory) {
  getIt<RuntimeConfig>().setPromptDirectory(directory);
}

/// Installs the diagnostics sink for a prompt file the context builder could
/// not use (docs/spec/prompts-config.md, section 13.3).
///
/// The daemon installs a stderr sink, because the builder's `dart:developer`
/// default is invisible without an attached VM service. A `null` [warning]
/// restores that default, which is the fail-safe choice for tests.
void registerPromptWarning(PromptWarning? warning) {
  getIt<RuntimeConfig>().setPromptWarning(warning);
}

/// Marks that [registerExtensionSigning] installed the real ports, so a second
/// call can be rejected even though the fail-closed defaults also register the
/// same port types.
final class _ExtensionSigningInstalled {
  const new();
}

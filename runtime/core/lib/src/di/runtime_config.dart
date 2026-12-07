// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../application/agent/agent_config.dart';
import '../application/agent/agent_defaults.dart';
import '../application/agent/profile_agent_config.dart';
import '../domain/policy.dart';
import '../domain/profile.dart';

/// The mutable part of the composition: the active profile and the two
/// components derived from it.
///
/// `configureCore` stays synchronous and registers the fail-closed defaults
/// (open question Q10). `registerProfile` fills this holder in afterwards,
/// before the singletons that read it are first resolved, so the container
/// never has to unregister and re-register a lazy singleton.
final class RuntimeConfig {
  PolicyGate _policy = PolicyGate(const {}, false);
  AgentConfig _agentConfig = const FailClosedAgentConfig();
  Profile? _profile;
  int? _llmContextTokens;
  Duration? _llmCallTimeout;
  int _llmRetryAttempts = 0;
  List<String> _llmRedactionSecrets = const <String>[];
  String? _promptDirectory;
  PromptWarning? _promptWarning;

  /// The decision point of the active composition.
  PolicyGate get policy => _policy;

  /// Per-profile risk overrides of the active composition.
  AgentConfig get agentConfig => _agentConfig;

  /// The installed profile, or `null` before `registerProfile`.
  Profile? get profile => _profile;

  /// The directory holding the profile `.prompt` files, or `null` when the
  /// composition root did not install one
  /// (docs/spec/prompts-config.md, section 14.1).
  String? get promptDirectory => _promptDirectory;

  /// Records the directory the context builder reads `.prompt` files from.
  ///
  /// `null` keeps the built-in context fallback, which is also the fail-safe
  /// default when no directory is configured.
  void setPromptDirectory(String? directory) {
    _promptDirectory = directory;
  }

  /// The diagnostics sink for a prompt file the context builder skipped, or
  /// `null` when none was installed.
  PromptWarning? get promptWarning => _promptWarning;

  /// Records the diagnostics sink for a skipped prompt file.
  ///
  /// `null` keeps the builder's `dart:developer` default, which is invisible
  /// without an attached VM service; the daemon installs a stderr sink.
  void setPromptWarning(PromptWarning? warning) {
    _promptWarning = warning;
  }

  /// The provider's reported context window in tokens, or `null` when it
  /// reported none (ADR-0031).
  int? get llmContextTokens => _llmContextTokens;

  /// Records the provider's reported context window.
  ///
  /// `null` turns context compaction off, which is the fail-safe default: no
  /// window is invented.
  void setLlmContextTokens(int? tokens) {
    _llmContextTokens = tokens;
  }

  /// The configured per-call timeout, or `null` when none was configured.
  Duration? get llmCallTimeout => _llmCallTimeout;

  /// The configured retry budget; `0` makes exactly one call.
  int get llmRetryAttempts => _llmRetryAttempts;

  /// The configured secrets the redacting decorator removes from errors.
  List<String> get llmRedactionSecrets => _llmRedactionSecrets;

  /// Records the provider decorator settings of the active composition.
  ///
  /// The empty defaults keep today's behaviour: no timeout decorator, one
  /// call, and no configured secret.
  void setLlmTuning({
    Duration? callTimeout,
    int retryAttempts = 0,
    Iterable<String> redactionSecrets = const <String>[],
  }) {
    _llmCallTimeout = callTimeout;
    _llmRetryAttempts = retryAttempts;
    _llmRedactionSecrets = List.unmodifiable(
      redactionSecrets.where((secret) => secret.isNotEmpty),
    );
  }

  /// Installs [profile] and rebuilds the policy and the agent config from it.
  ///
  /// `hasInteractiveChannel` is false until an approval channel exists (M2;
  /// a cancellable transport is M4). Without one, an `ask` rule denies.
  void install(Profile profile, {bool hasInteractiveChannel = false}) {
    _profile = profile;
    _policy = PolicyGate(profile.riskRules, hasInteractiveChannel);
    _agentConfig = ProfileAgentConfig(profile);
  }
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `alterione` executable: it wires the CLI commands and the `serve`
/// command to the core, and nothing else.
///
/// This is the composition root of the binary (docs/spec/architecture.md,
/// section 6; docs/spec/clients-cli.md, section 19). It reads the token file
/// and the daemon base URL from [HomePaths], constructs an [AlteriOneCli] for
/// the client commands, and constructs and drives the core [Daemon] for
/// `serve`. The business logic lives in `alteri_one_cli` and `alteri_one_core`;
/// this package only wires them and maps the result to a process exit code.
///
/// The model port for `serve` is injected: a concrete build (or a test) hands
/// in the [LlmPort] produced by the provider DI (`registerProviders` /
/// [ProviderRegistry]). This package never imports a provider directly
/// (docs/spec/architecture.md, section 6).
library;

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:alteri_one_core/alteri_one_core.dart';

import 'src/build/build_command.dart';

/// Runs `alterione` with [args] and returns the process exit code.
///
/// [environment] is the process environment the paths and the config read;
/// [out] and [err] are the standard streams; [stdin] feeds the interactive
/// commands. [serveLlm] is the model port `serve` runs; [providers] is the
/// provider DI a build uses to produce it when [serveLlm] is absent.
/// [registerBuiltIns] registers the build's built-in extensions against the
/// [BuiltInExtensionContext] the composition root builds after `Daemon.load`
/// (M8 Step 4; Option B); it defaults to a no-op. [serveStop] completes to
/// stop `serve`; it defaults to `SIGTERM` (section 18.2).
/// [serveShutdownTimeout] bounds step 2 of the shutdown (default 30 s); a test
/// shortens it so a parked tool is abandoned without a real 30 s wait.
Future<int> runAlteriOne(
  List<String> args, {
  Map<String, String>? environment,
  StringSink? out,
  StringSink? err,
  Stream<String>? stdin,
  LlmPort? serveLlm,
  List<ModelProvider> providers = const <ModelProvider>[],
  ToolRegistry? toolRegistry,
  List<MemoryBackendHandle> memoryBackends = const <MemoryBackendHandle>[],
  MemoryBackendPortResolver? memoryBackendResolver,
  void Function(ExtensionContext) registerBuiltIns = _noBuiltIns,
  Stream<void>? serveStop,
  Duration serveShutdownTimeout = const Duration(seconds: 30),
}) async {
  final env = environment ?? Platform.environment;
  final stdoutSink = out ?? stdout;
  final stderrSink = err ?? stderr;

  if (args.isNotEmpty && (args.first == '--help' || args.first == '-h')) {
    _printUsage(stdoutSink);
    return ExitCode.success;
  }

  if (args.isNotEmpty && args.first == 'serve') {
    return await _serve(
      environment: env,
      out: stdoutSink,
      err: stderrSink,
      serveLlm: serveLlm,
      providers: providers,
      toolRegistry: toolRegistry,
      memoryBackends: memoryBackends,
      memoryBackendResolver: memoryBackendResolver,
      registerBuiltIns: registerBuiltIns,
      serveStop: serveStop,
      serveShutdownTimeout: serveShutdownTimeout,
    );
  }

  if (args.isNotEmpty && args.first == 'build') {
    return await runBuild(
      args.skip(1).toList(),
      out: stdoutSink,
      err: stderrSink,
      environment: env,
    );
  }

  final paths = HomePaths.fromEnvironment(environment: env);
  final config = _loadConfig(paths, env);
  final baseUrl = Uri(
    scheme: 'http',
    host: config.bindHost,
    port: config.bindPort,
  );
  final token = TokenStore(paths.config).readExisting();
  final cli = AlteriOneCli(
    baseUrl: baseUrl,
    token: token,
    out: stdoutSink,
    err: stderrSink,
    stdin: stdin,
    serviceHome: env['HOME'] ?? env['USERPROFILE'],
    serviceMode: config.mode,
  );
  return await cli.run(args);
}

Future<int> _serve({
  required Map<String, String> environment,
  required StringSink out,
  required StringSink err,
  required LlmPort? serveLlm,
  required List<ModelProvider> providers,
  required ToolRegistry? toolRegistry,
  required List<MemoryBackendHandle> memoryBackends,
  required MemoryBackendPortResolver? memoryBackendResolver,
  required void Function(ExtensionContext) registerBuiltIns,
  required Stream<void>? serveStop,
  required Duration serveShutdownTimeout,
}) async {
  final paths = HomePaths.fromEnvironment(environment: environment);
  final Daemon daemon;
  try {
    daemon = await Daemon.load(
      paths: paths,
      environment: environment,
      shutdownTimeout: serveShutdownTimeout,
    );
  } on ConfigurationException catch (error) {
    err.writeln('serve: ${error.message}');
    return ExitCode.configuration;
  }

  // The provider reports its context window at probe time; it drives context
  // compaction (ADR-0031). An injected `serveLlm` carries no capabilities, so
  // its window is unknown and compaction stays off.
  final ({LlmPort? llm, int? contextTokens, ModelConfig? config}) model;
  try {
    model = serveLlm != null
        ? (llm: serveLlm, contextTokens: null, config: null)
        : await _llmFromProviders(
            providers,
            daemon.models,
            daemon.profile.model,
          );
  } on ConfigurationException catch (error) {
    // A profile whose `model` has no `models` entry fails closed before the
    // daemon locks anything (section 14.3); the message names the model and
    // never a secret.
    err.writeln('serve: ${error.message}');
    return ExitCode.configuration;
  } on LlmUnavailable catch (error) {
    // The provider reports an unreachable or unready server at probe time. The
    // message is bounded and secret-free by the provider contract; the status
    // is `null` for a transport error.
    err.writeln(
      'serve: model provider unavailable '
      '(${error.status ?? 'transport'}): ${error.message}',
    );
    return ExitCode.failure;
  }
  final llm = model.llm;
  if (llm == null) {
    err.writeln(
      'serve: no model provider is configured for this build; '
      'a personal build wires one into the binary',
    );
    return ExitCode.configuration;
  }

  // Build the built-in context after the daemon loaded the merged config, so
  // the daemon-injected `mcp` and `lsp` blocks reach each built-in extension
  // through `ExtensionContext.config` (M8 Step 4 / M7 Step 7; Option B). The
  // same context collects the tools and memory backends the daemon serves.
  final context = BuiltInExtensionContext(
    blocks: {'mcp': daemon.mcpBlock, 'lsp': daemon.lspBlock},
  );
  registerBuiltIns(context);

  final Stream<void> stop = serveStop ?? _sigterm();
  // The platform stop source (section 18.7, T20): a real IPC endpoint on
  // Windows, a documented no-op on Linux/macOS where SIGTERM stops the process.
  // The daemon listens to it and runs the same section 18.2 shutdown; the
  // SIGTERM/test [stop] stream drives the same [Daemon.stop] on every platform.
  // On Windows the bound port is written to the data dir so a stop helper (the
  // logon task) discovers the loopback endpoint without a fixed port.
  final StopSignal platformStop = await platformStopSignal(
    portFile: _join(paths.data, 'alterione.stop.port'),
  );
  final StreamSubscription<void> subscription = stop.listen(
    (_) => daemon.stop(),
  );

  // The decorator settings come from the profile's validated `models` entry
  // (ADR-0051). A model injected as [serveLlm] carries no entry, so the
  // defaults keep today's behaviour: the provider's own timeout is the only
  // guard, one call is made, and no configured secret exists.
  final modelConfig = model.config;
  final secrets = <String>[
    if (modelConfig != null && modelConfig.apiKey != null) modelConfig.apiKey!,
  ];
  try {
    await daemon.start(
      llm: llm,
      contextWindowTokens: model.contextTokens,
      callTimeout: modelConfig?.timeout,
      retryAttempts: modelConfig?.retryAttempts ?? 0,
      redactionSecrets: secrets,
      stopSignal: platformStop,
      toolRegistry: toolRegistry ?? context.registry,
      memoryBackends: context.memoryBackends,
      memoryBackendResolver: memoryBackendResolver,
    );
  } on StateError catch (error) {
    await subscription.cancel();
    await platformStop.close();
    // A held single-instance lock (section 18.1) lands here: clear message,
    // non-zero exit.
    err.writeln('serve: ${error.message}');
    return ExitCode.failure;
  } on ConfigurationException catch (error) {
    await subscription.cancel();
    await platformStop.close();
    // A profile whose `tool_risks` lowers a tool's declared risk (section 14.3)
    // is rejected at start; the daemon already released its lock.
    err.writeln('serve: ${error.message}');
    return ExitCode.configuration;
  }

  out.writeln('alterione: serving on port ${daemon.port}');
  final trust = daemon.extensionTrustStatus;
  if (trust != null) {
    out.writeln('alterione: extension trust: ${trust.wire}');
  }
  // Completes when the section 18.2 shutdown finishes, whichever stop source
  // fired (SIGTERM, the test stream, or the Windows IPC endpoint).
  await daemon.stopped;
  await subscription.cancel();
  return ExitCode.success;
}

/// Builds the model port from the provider DI, or `null` when none is given.
///
/// The profile's `model` selects an entry from the validated `models` block
/// (docs/spec/providers.md, section 12.3); that entry's [ModelConfig.options]
/// is passed to `probe` and `create` instead of the empty map that made a
/// served daemon fail with "base_url is required". A model that is not
/// configured, or one whose `provider` kind is not registered, throws
/// [ConfigurationException] before any provider is called; the message names
/// the model and never a secret. The provider packages are never imported here
/// (docs/spec/architecture.md, section 6).
///
/// The returned `contextTokens` is the provider's reported context window
/// (`LlmCapabilities.contextTokens`, ADR-0031), or `null` when it reports none.
/// `serve` hands it to the daemon, which turns compaction off for `null`.
/// The returned `config` is the selected `models` entry, or `null` when this
/// build has no provider; `serve` reads the decorator settings from it
/// (ADR-0051).
Future<({LlmPort? llm, int? contextTokens, ModelConfig? config})>
_llmFromProviders(
  List<ModelProvider> providers,
  Map<String, ModelConfig> models,
  String profileModel,
) async {
  if (providers.isEmpty) {
    return (llm: null, contextTokens: null, config: null);
  }

  final found = models[profileModel];
  if (found == null) {
    throw ConfigurationException(
      'the profile model "$profileModel" has no entry under "models" in '
      'alterione.yaml',
    );
  }
  final modelConfig = found;

  final registry = ProviderRegistry()..registerAll(providers);
  if (!registry.isRegistered(modelConfig.provider)) {
    throw ConfigurationException(
      'model "${modelConfig.id}" uses provider "${modelConfig.provider}", '
      'which this build does not register',
    );
  }
  final provider = registry[modelConfig.provider];
  final options = modelConfig.options;
  final capabilities = await provider.probe(options);
  return (
    llm: provider.create(options, capabilities),
    contextTokens: capabilities.contextTokens,
    config: modelConfig,
  );
}

DaemonConfig _loadConfig(HomePaths paths, Map<String, String> environment) {
  final file = File(_join(paths.config, DaemonConfigLoader.fileName));
  final fileYaml = file.existsSync() ? file.readAsStringSync() : null;
  return const DaemonConfigLoader().load(
    fileYaml: fileYaml,
    environment: environment,
  );
}

Stream<void> _sigterm() {
  if (Platform.isWindows) {
    // Windows has no SIGTERM for this purpose; the stop path is T20 (Step 12).
    return const Stream<void>.empty();
  }
  return ProcessSignal.sigterm.watch();
}

void _printUsage(StringSink out) {
  out.writeln('usage: alterione <command> [options]');
  out.writeln(
    'commands: serve, build, service, status, run, chat, watch, doctor',
  );
}

String _join(String base, String suffix) {
  final b = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  return '$b/$suffix';
}

/// The default `registerBuiltIns`: registers no built-in extension.
void _noBuiltIns(ExtensionContext _) {}

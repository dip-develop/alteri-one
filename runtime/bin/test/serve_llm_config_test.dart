// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// `serve` maps the profile's `model` to the validated `models` entry and hands
/// that entry's options to the provider (docs/spec/providers.md, section 12.3).
library;

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_bin/alteri_one_bin.dart';
import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// A [ModelProvider] that records the options `probe` and `create` receive.
final class _RecordingProvider implements ModelProvider {
  Map<String, Object?>? probeOptions;
  Map<String, Object?>? createOptions;

  @override
  String get kind => 'fake';

  @override
  Map<String, Object?> get optionsSchema => const <String, Object?>{};

  @override
  Future<LlmCapabilities> probe(Map<String, Object?> options) async {
    probeOptions = options;
    return LlmCapabilities(true, true, true, 8192);
  }

  @override
  LlmPort create(Map<String, Object?> options, LlmCapabilities capabilities) {
    createOptions = options;
    return _FakeLlm();
  }
}

/// A [ModelProvider] whose probe reports an unavailable server.
final class _UnavailableProvider implements ModelProvider {
  @override
  String get kind => 'fake';

  @override
  Map<String, Object?> get optionsSchema => const <String, Object?>{};

  @override
  Future<LlmCapabilities> probe(Map<String, Object?> options) async {
    throw const LlmUnavailable(503, 'health check failed');
  }

  @override
  LlmPort create(Map<String, Object?> options, LlmCapabilities capabilities) =>
      _FakeLlm();
}

/// A [LlmPort] that finishes every turn with no tool calls.
final class _FakeLlm implements LlmPort {
  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async => Turn('ok', Message.assistant('ok'), const <ToolCall>[]);
}

Future<void> _waitForServing(StringBuffer out) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!out.toString().contains('serving on port') &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory home;
  late Map<String, String> environment;
  late Directory configDir;
  late File profileFile;

  setUp(() async {
    applyBlocDefaults();
    home = await Directory.systemTemp.createTemp('bin_models_config_test_');
    environment = {'ALTERIONE_HOME': home.path};
    configDir = Directory('${home.path}/.config/alterione');
    final profiles = Directory('${configDir.path}/profiles');
    await profiles.create(recursive: true);
    profileFile = File('${profiles.path}/assistant.yaml');
    await profileFile.writeAsString(
      'id: assistant\n'
      'model: local\n'
      'prompt: assistant\n',
    );
    await File('${configDir.path}/alterione.yaml').writeAsString(
      'models:\n'
      '  local:\n'
      '    provider: fake\n'
      '    base_url: http://127.0.0.1:8080/v1\n'
      '    model: served\n'
      '    api_key: super-secret-value\n'
      '    timeout_seconds: 120\n'
      '    retry:\n'
      '      attempts: 3\n'
      '    capabilities:\n'
      '      native_tools: "true"\n'
      '      parallel_tool_calls: true\n',
    );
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

  test(
    'the resolved model options reach the provider probe and create',
    () async {
      final provider = _RecordingProvider();
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final StreamController<void> stop = StreamController<void>();

      final Future<int> running = runAlteriOne(
        <String>['serve'],
        environment: environment,
        out: out,
        err: err,
        providers: <ModelProvider>[provider],
        serveStop: stop.stream,
      );

      await _waitForServing(out);
      expect(out.toString(), contains('serving on port'));

      // The same entry configures the decorator chain (ADR-0051). The daemon
      // resets the container on stop, so read it while it is serving.
      final factory = getIt<AgentDepsFactory>();
      expect(factory.callTimeout, const Duration(seconds: 120));
      expect(factory.retryAttempts, 3);
      expect(factory.redactionSecrets, contains('super-secret-value'));

      stop.add(null);
      final int code = await running;
      await stop.close();

      expect(code, ExitCode.success, reason: err.toString());
      expect(provider.probeOptions, isNotNull);
      expect(provider.createOptions, isNotNull);
      expect(provider.probeOptions, same(provider.createOptions));
      expect(provider.probeOptions, {
        'base_url': 'http://127.0.0.1:8080/v1',
        'model': 'served',
        'api_key': 'super-secret-value',
        'timeout_seconds': 120,
        'retry': {'attempts': 3},
        'capabilities': {'native_tools': 'true', 'parallel_tool_calls': true},
      });
    },
  );

  test('a profile naming a missing model fails closed without a secret', () async {
    await profileFile.writeAsString(
      'id: assistant\n'
      'model: missing-model\n'
      'prompt: assistant\n',
    );

    final StringBuffer err = StringBuffer();
    final int code = await runAlteriOne(
      <String>['serve'],
      environment: environment,
      out: StringBuffer(),
      err: err,
      providers: <ModelProvider>[_RecordingProvider()],
    );

    expect(code, ExitCode.configuration);
    expect(
      err.toString(),
      contains(
        'serve: the profile model "missing-model" has no entry under "models" '
        'in alterione.yaml',
      ),
    );
    expect(err.toString(), isNot(contains('super-secret-value')));
  });

  test('an unknown provider kind fails closed naming the model', () async {
    await File('${configDir.path}/alterione.yaml').writeAsString(
      'models:\n'
      '  local:\n'
      '    provider: unknown\n'
      '    base_url: http://127.0.0.1:8080/v1\n'
      '    model: served\n'
      '    api_key: super-secret-value\n',
    );

    final StringBuffer err = StringBuffer();
    final int code = await runAlteriOne(
      <String>['serve'],
      environment: environment,
      out: StringBuffer(),
      err: err,
      providers: <ModelProvider>[_RecordingProvider()],
    );

    expect(code, ExitCode.configuration);
    expect(
      err.toString(),
      contains(
        'serve: model "local" uses provider "unknown", which this build does '
        'not register',
      ),
    );
    expect(err.toString(), isNot(contains('super-secret-value')));
  });

  test('a probe failure is a clean, secret-free error', () async {
    final StringBuffer err = StringBuffer();
    final int code = await runAlteriOne(
      <String>['serve'],
      environment: environment,
      out: StringBuffer(),
      err: err,
      providers: <ModelProvider>[_UnavailableProvider()],
    );

    expect(code, ExitCode.failure);
    expect(
      err.toString(),
      contains('serve: model provider unavailable (503): health check failed'),
    );
    expect(err.toString(), isNot(contains('super-secret-value')));
  });
}

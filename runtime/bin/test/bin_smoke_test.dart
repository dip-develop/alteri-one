// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Smoke tests for the `alterione` binary wiring (docs/plan/M4.md Step 11):
/// `--help`, `status` against a stopped daemon, and `serve` startup/shutdown.
///
/// The daemon runs on a temporary `ALTERIONE_HOME` with a fake [LlmPort] and an
/// ephemeral port, so the test never touches the developer's home directory or
/// binds a fixed external port.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_bin/alteri_one_bin.dart';
import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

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

void main() {
  late Directory home;
  late Map<String, String> environment;

  setUp(() async {
    applyBlocDefaults();
    home = await Directory.systemTemp.createTemp('bin_test_');
    environment = {'ALTERIONE_HOME': home.path};
    // A minimal profile the daemon's config loader accepts (section 14.3).
    final profiles = Directory('${home.path}/.config/alterione/profiles');
    await profiles.create(recursive: true);
    await File('${profiles.path}/assistant.yaml').writeAsString(
      'id: assistant\n'
      'model: local\n'
      'prompt: assistant\n'
      'tools: [ext__echo]\n'
      'risk_rules:\n'
      '  read: allow\n',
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

  test('--help exits 0 and prints usage', () async {
    final StringBuffer out = StringBuffer();
    final int code = await runAlteriOne(
      <String>['--help'],
      environment: environment,
      out: out,
      err: StringBuffer(),
    );
    expect(code, ExitCode.success);
    expect(out.toString(), contains('usage: alterione'));
  });

  test('status against a stopped daemon exits 3 and suggests serve', () async {
    final StringBuffer err = StringBuffer();
    final int code = await runAlteriOne(
      <String>['status'],
      environment: environment,
      out: StringBuffer(),
      err: err,
    );
    expect(code, ExitCode.daemonUnavailable);
    expect(err.toString(), contains('alterione serve'));
  });

  test('serve starts and shuts down cleanly on stop', () async {
    final StringBuffer out = StringBuffer();
    final StreamController<void> stop = StreamController<void>();

    final Future<int> running = runAlteriOne(
      <String>['serve'],
      environment: environment,
      out: out,
      err: StringBuffer(),
      serveLlm: _FakeLlm(),
      serveStop: stop.stream,
    );

    // Wait until the daemon reports it is serving (ephemeral port).
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!out.toString().contains('serving on port') &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(out.toString(), contains('serving on port'));

    // Signal the stop the way SIGTERM would; the daemon runs section 18.2.
    stop.add(null);
    final int code = await running;
    await stop.close();

    expect(code, ExitCode.success);
  });

  test('serve rejects a profile that lowers a tool risk', () async {
    // The registry tool `echo` declares `write`; the profile lowers it to
    // `read`, so `Daemon.start` throws and `_serve` maps it to a config exit.
    await File('${home.path}/.config/alterione/profiles/assistant.yaml')
        .writeAsString(
          'id: assistant\n'
          'model: local\n'
          'prompt: assistant\n'
          'tools: [ext__echo]\n'
          'tool_risks:\n'
          '  echo: read\n'
          'risk_rules:\n'
          '  read: allow\n',
        );

    final StringBuffer err = StringBuffer();
    final int code = await runAlteriOne(
      <String>['serve'],
      environment: environment,
      out: StringBuffer(),
      err: err,
      serveLlm: _FakeLlm(),
      toolRegistry: _OneToolRegistry(_WriteRiskTool()),
    );

    expect(code, ExitCode.configuration);
    expect(err.toString(), contains('serve:'));
    // The failed start released the lock: a fresh acquire succeeds.
    final reacquired = InstanceLock.acquire(
      HomePaths.resolve(alterioneHome: home.path).data,
    );
    expect(reacquired, isA<LockAcquired>());
    (reacquired as LockAcquired).lock.release();
  });

  test(
    'SIGTERM during a tool call stops cleanly: interrupted run, lock freed',
    () async {
      // A tool that parks until the shutdown timeout abandons it, so the serve
      // process is mid-call when the stop signal (SIGTERM's stand-in) arrives.
      final tool = _BlockingTool();
      final StringBuffer out = StringBuffer();
      final StreamController<void> stop = StreamController<void>();

      final Future<int> running = runAlteriOne(
        <String>['serve'],
        environment: environment,
        out: out,
        err: StringBuffer(),
        serveLlm: _ToolRequestingLlm('ext__echo'),
        toolRegistry: _OneToolRegistry(tool),
        serveStop: stop.stream,
        serveShutdownTimeout: const Duration(milliseconds: 50),
      );

      // Wait until the daemon reports it is serving (ephemeral port).
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!out.toString().contains('serving on port') &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(out.toString(), contains('serving on port'));
      final port = _portFromOutput(out.toString());
      final token = TokenStore(
        HomePaths.resolve(alterioneHome: home.path).config,
      ).readExisting()!;

      // Start a run over HTTP; the run reaches the parked tool call.
      final created = await _post(port, 'v1/runs', token, {
        'profile': 'assistant',
        'input': 'hi',
      });
      expect(created.status, anyOf(200, 201, 202));
      await tool.entered.future;

      // Signal the stop the way SIGTERM would; the daemon runs section 18.2 and
      // abandons the parked tool at the (short) timeout, marking the run
      // interrupted.
      stop.add(null);
      final int code = await running.timeout(const Duration(seconds: 10));
      await stop.close();

      // The process exited cleanly after the graceful shutdown.
      expect(code, ExitCode.success);
      // The lock was released: a fresh daemon can acquire it on the same home.
      final reacquired = InstanceLock.acquire(
        HomePaths.resolve(alterioneHome: home.path).data,
      );
      expect(reacquired, isA<LockAcquired>());
      (reacquired as LockAcquired).lock.release();
    },
  );
}

/// Parses the ephemeral port from the daemon's `serving on port <n>` line.
int _portFromOutput(String output) {
  final match = RegExp(r'serving on port (\d+)').firstMatch(output);
  if (match == null) throw StateError('no serving port in output');
  return int.parse(match.group(1)!);
}

/// Issues one `POST` with a bearer token and returns the status and body.
Future<({int status, String body})> _post(
  int port,
  String path,
  String token,
  Object? body,
) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(
      'POST',
      Uri.parse('http://localhost:$port/$path'),
    );
    request.headers.set('host', 'localhost');
    request.headers.set('authorization', 'Bearer $token');
    final encoded = jsonEncode(body);
    request.headers.contentLength = encoded.length;
    request.write(encoded);
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: text);
  } finally {
    client.close();
  }
}

/// A [LlmPort] whose first turn requests [toolName] and whose second turn
/// finishes, so a run reaches an active tool call.
final class _ToolRequestingLlm implements LlmPort {
  new(this.toolName);

  final String toolName;
  int _call = 0;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    if (_call++ == 0) {
      final toolCall = ToolCall.valid(
        id: 'c1',
        name: toolName,
        input: const {},
      );
      return Turn('', Message.assistant('', [toolCall]), [toolCall]);
    }
    return Turn('done', Message.assistant('done'), const []);
  }
}

/// A [ToolPort] whose [call] parks until the shutdown timeout abandons it.
final class _BlockingTool implements ToolPort {
  /// Completes when [call] is entered.
  final Completer<void> entered = Completer<void>();

  @override
  ToolSpec get spec => ToolSpec.defaults(
    name: 'echo',
    llmName: 'ext__echo',
    description: 'echo',
    risk: Risk.read,
  );

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async {
    if (!entered.isCompleted) entered.complete();
    // Never completes: the shutdown timeout must abandon it.
    await Completer<void>().future;
    return 'ok';
  }
}

/// A [ToolPort] that declares the `write` risk for canonical name `echo`.
final class _WriteRiskTool implements ToolPort {
  @override
  ToolSpec get spec => ToolSpec.defaults(
    name: 'echo',
    llmName: 'ext__echo',
    description: 'echo',
    risk: Risk.write,
  );

  @override
  Future<Object?> call(Map<String, Object?> input, CancelToken cancel) async =>
      'ok';
}

/// A [ToolRegistry] that returns a single [tool] for every step.
final class _OneToolRegistry implements ToolRegistry {
  new(this.tool);

  final ToolPort tool;

  @override
  ToolSet snapshot(String profile) => ToolSet([tool]);
}

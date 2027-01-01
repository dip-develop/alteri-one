// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// End-to-end built-in configuration delivery (M8 Step 4; Option B): the
/// daemon loads the merged `mcp` block, injects it into the
/// [BuiltInExtensionContext] the composition root builds after `Daemon.load`,
/// and hands that context to `registerBuiltIns`, so a built-in extension reads
/// its own block through `ExtensionContext.config`.
library;

import 'dart:async';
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

/// A fake built-in extension that records the `mcp` and `lsp` blocks it read in
/// `register`.
final class _RecordingBuiltIn {
  Object? seenMcp;
  Object? seenLsp;

  void register(ExtensionContext ctx) {
    seenMcp = ctx.config('mcp');
    seenLsp = ctx.config('lsp');
  }
}

void main() {
  late Directory home;
  late Map<String, String> environment;
  late _RecordingBuiltIn builtIn;

  setUp(() async {
    applyBlocDefaults();
    home = await Directory.systemTemp.createTemp('bin_config_test_');
    environment = {'ALTERIONE_HOME': home.path};
    builtIn = _RecordingBuiltIn();

    final config = Directory('${home.path}/.config/alterione');
    final profiles = Directory('${config.path}/profiles');
    await profiles.create(recursive: true);
    await File('${profiles.path}/assistant.yaml').writeAsString(
      'id: assistant\n'
      'model: local\n'
      'prompt: assistant\n'
      'risk_rules:\n'
      '  read: allow\n',
    );
    // A staged `mcp` block the daemon parses into specs and re-serializes as
    // the block the built-in context delivers (section 28.3), alongside an
    // `lsp` block (section 28.2).
    await File('${config.path}/alterione.yaml').writeAsString(
      'mcp:\n'
      '  servers:\n'
      '    issues:\n'
      '      transport: stdio\n'
      '      command: [echo]\n'
      'lsp:\n'
      '  servers:\n'
      '    dart:\n'
      '      command: [dart, language-server]\n'
      '      languages: [dart]\n'
      '      permissions: [process:dart]\n',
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
    'a built-in registered via registerBuiltIns sees the real mcp block',
    () async {
      final StringBuffer out = StringBuffer();
      final StreamController<void> stop = StreamController<void>();

      final Future<int> running = runAlteriOne(
        <String>['serve'],
        environment: environment,
        out: out,
        err: StringBuffer(),
        serveLlm: _FakeLlm(),
        serveStop: stop.stream,
        registerBuiltIns: (ctx) => builtIn.register(ctx),
      );

      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!out.toString().contains('serving on port') &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(out.toString(), contains('serving on port'));

      stop.add(null);
      final int code = await running;
      await stop.close();
      expect(code, ExitCode.success);

      // The built-in read the daemon-injected block, not a build-time literal.
      final seen = builtIn.seenMcp;
      expect(seen, isA<Map<String, Object?>>());
      final servers = (seen! as Map<String, Object?>)['servers'];
      expect(servers, isA<Map<String, Object?>>());
      final issues = (servers! as Map<String, Object?>)['issues'];
      expect(issues, isA<Map<String, Object?>>());
      expect((issues! as Map<String, Object?>)['transport'], 'stdio');
      expect((issues as Map<String, Object?>)['command'], ['echo']);

      // The built-in read the daemon-injected `lsp` block too.
      final seenLsp = builtIn.seenLsp;
      expect(seenLsp, isA<Map<String, Object?>>());
      final lspServers = (seenLsp! as Map<String, Object?>)['servers'];
      expect(lspServers, isA<Map<String, Object?>>());
      final dart = (lspServers! as Map<String, Object?>)['dart'];
      expect(dart, isA<Map<String, Object?>>());
      expect((dart! as Map<String, Object?>)['command'], [
        'dart',
        'language-server',
      ]);
      expect((dart as Map<String, Object?>)['languages'], ['dart']);
      expect(dart['permissions'], ['process:dart']);
    },
  );
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';

import 'demo_tools.dart';
import 'dev_home.dart';
import 'scripted_llm.dart';

/// A started daemon, its dev home, and the values the client needs.
final class DevHarness {
  new _internal(this.daemon, this.home, this.token, this.baseUrl);

  /// The running daemon; [stop] shuts it down.
  final Daemon daemon;

  /// The prepared dev home.
  final DevHome home;

  /// The bearer token the daemon wrote to `<config>/token`.
  final String token;

  /// `http://127.0.0.1:<bound port>`, with the ephemeral port resolved.
  final Uri baseUrl;

  /// Starts the harness on [root] at [port] (`0` binds an ephemeral port).
  ///
  /// The same port is passed as a CLI flag, which wins over an existing
  /// `alterione.yaml` (docs/spec/prompts-config.md, section 14.2). The server
  /// advertises protocol version 1 with SSE, like the real composition root.
  static Future<DevHarness> start({
    required String root,
    required int port,
    required DevScenario scenario,
    Duration shutdownTimeout = const Duration(seconds: 5),
  }) async {
    final home = await prepareDevHome(root: root, port: port);
    final daemon = await Daemon.load(
      paths: home.paths,
      cliFlags: {'port': '$port'},
      serverInfo: ServerInfo(
        protocolVersion: 1,
        sdk: '3.14.0',
        capabilities: const ['sse'],
      ),
      shutdownTimeout: shutdownTimeout,
    );
    await daemon.start(
      llm: ScriptedLlm(scenario),
      toolRegistry: DemoToolRegistry(),
    );
    final token = TokenStore(home.paths.config).readExisting();
    if (token == null) {
      await daemon.stop();
      throw StateError(
        'the daemon did not write a token in ${home.paths.config}',
      );
    }
    return DevHarness._internal(
      daemon,
      home,
      token,
      Uri.parse('http://127.0.0.1:${daemon.port}'),
    );
  }

  /// The token file the client's manual gate can read.
  String get tokenFile => TokenStore(home.paths.config).tokenPath;

  /// The `flutter run` command that points the client at this daemon.
  String get flutterRunCommand =>
      'cd clients/app && flutter run -d linux '
      '--dart-define=ALTERIONE_BASE_URL=$baseUrl '
      '--dart-define=ALTERIONE_TOKEN_FILE=$tokenFile';

  /// Runs the section 18.2 shutdown sequence.
  Future<void> stop() => daemon.stop();
}

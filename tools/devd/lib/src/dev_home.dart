// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';

/// The profile and configuration the harness seeds for the client.
///
/// The layout matches [HomePaths] so `ALTERIONE_HOME` points at one directory
/// (docs/spec/deployment.md, section 18.3). Existing files are never
/// overwritten: a developer's edits under the dev home survive a restart.
///
/// The profile lists the demo write tool and asks for `write` approval, so the
/// `approval` scenario blocks on the API approval transport and the `final`
/// scenario still completes because the scripted model calls no tool.
const String devProfileYaml = '''
id: assistant
model: local
prompt: assistant
tools: [devd__save]
risk_rules:
  read: allow
  write: ask
  external: allow
  destructive: deny
''';

/// A prepared dev home: its root and the resolved daemon paths.
final class DevHome {
  new(this.root, this.paths);

  /// The directory passed as `--home`.
  final String root;

  /// The configuration, data, and cache paths under [root].
  final HomePaths paths;

  /// The active profile file.
  String get profilePath => '${paths.config}/profiles/assistant.yaml';

  /// The daemon configuration file.
  String get configPath => '${paths.config}/alterione.yaml';
}

/// Creates [root] with `alterione.yaml` and `profiles/assistant.yaml` if they
/// are absent, and returns the resolved paths.
///
/// [port] is written as `api.port` into a fresh `alterione.yaml`; the harness
/// passes the same port as a CLI flag, which wins over the file for an
/// existing home (section 14.2).
Future<DevHome> prepareDevHome({
  required String root,
  required int port,
}) async {
  final paths = HomePaths.resolve(alterioneHome: root);
  final configDir = Directory(paths.config)..createSync(recursive: true);

  final configFile = File('${configDir.path}/alterione.yaml');
  if (!configFile.existsSync()) {
    await configFile.writeAsString(
      'api:\n'
      '  bind: 127.0.0.1\n'
      '  port: $port\n',
      flush: true,
    );
  }

  final profileDir = Directory('${configDir.path}/profiles')
    ..createSync(recursive: true);
  final profileFile = File('${profileDir.path}/assistant.yaml');
  if (!profileFile.existsSync()) {
    await profileFile.writeAsString(devProfileYaml, flush: true);
  }

  // The profile names this prompt; seed it so the daemon does not warn on every
  // run. Existing files are never overwritten.
  final promptDir = Directory('${configDir.path}/prompts')
    ..createSync(recursive: true);
  final promptFile = File('${promptDir.path}/assistant.prompt');
  if (!promptFile.existsSync()) {
    await promptFile.writeAsString(
      '---\n'
      'config:\n'
      '  temperature: 0.2\n'
      '---\n'
      'You are the AlteriOne development assistant.\n',
      flush: true,
    );
  }

  return DevHome(root, paths);
}

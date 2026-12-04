// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory home;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('daemon_config_test_');
  });

  tearDown(() async {
    if (home.existsSync()) {
      await home.delete(recursive: true);
    }
  });

  HomePaths paths() => HomePaths.resolve(alterioneHome: home.path);

  /// Writes a minimal profile the daemon can parse.
  void writeProfile() {
    final file = File(
      '${paths().config}/profiles/${DaemonConfigLoader.profileFileName}',
    )..createSync(recursive: true);
    file.writeAsStringSync(
      'id: assistant\n'
      'model: local\n'
      'prompt: assistant\n'
      'tools: [ext__echo]\n'
      'risk_rules:\n'
      '  read: allow\n',
    );
  }

  group('Daemon.load triggers directory', () {
    test('loads and merges every triggers/*.yaml file', () async {
      writeProfile();
      final triggersDir = Directory('${paths().config}/triggers')
        ..createSync(recursive: true);
      File('${triggersDir.path}/daily.yaml').writeAsStringSync(
        'triggers:\n'
        '  - id: daily\n'
        '    profile: assistant\n'
        '    cron: "0 9 * * *"\n'
        '    max_per_hour: 60\n',
      );
      File('${triggersDir.path}/hook.yaml').writeAsStringSync(
        'triggers:\n'
        '  - id: hook\n'
        '    profile: assistant\n'
        '    webhook:\n'
        '      secret: \${env:ALTERIONE_HOOK_SECRET}\n',
      );

      final daemon = await Daemon.load(
        paths: paths(),
        environment: const {'ALTERIONE_HOOK_SECRET': 's3cr3t'},
      );

      expect(daemon.triggers, hasLength(2));
      final daily = daemon.triggers.firstWhere((t) => t.id == 'daily');
      expect(daily.cron, '0 9 * * *');
      expect(daily.maxPerHour, 60);
      final hook = daemon.triggers.firstWhere((t) => t.id == 'hook');
      expect(hook.webhookSecret, 's3cr3t');
    });

    test('is empty when the triggers directory is absent', () async {
      writeProfile();

      final daemon = await Daemon.load(paths: paths(), environment: const {});

      expect(daemon.triggers, isEmpty);
    });
  });
}

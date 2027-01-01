// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:test/test.dart';

final class _FakeRunner implements CommandRunner {
  final List<List<String>> commands = <List<String>>[];

  @override
  Future<CommandResult> run(List<String> command) async {
    commands.add(command);
    return const CommandResult(exitCode: 0, stdout: '', stderr: '');
  }
}

AlteriOneCli _cli({
  required _FakeRunner runner,
  required String home,
  required ServicePlatform platform,
  StringSink? out,
  StringSink? err,
}) => AlteriOneCli(
  baseUrl: Uri.parse('http://127.0.0.1:4242'),
  out: out ?? StringBuffer(),
  err: err ?? StringBuffer(),
  serviceHome: home,
  servicePlatform: platform,
  serviceRunner: runner,
);

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('alterione_cli_svc');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('service --binary', () {
    test('writes an absolute ExecStart', () async {
      final runner = _FakeRunner();
      final int code =
          await _cli(
            runner: runner,
            home: temp.path,
            platform: ServicePlatform.linux,
          ).run(<String>[
            'service',
            'install',
            '--binary',
            '/opt/alterione/bin/alterione',
          ]);

      expect(code, ExitCode.success);
      final String unit = File(
        '${temp.path}/.config/systemd/user/$systemdUnitFileName',
      ).readAsStringSync();
      expect(unit, contains('ExecStart=/opt/alterione/bin/alterione serve'));
    });

    test('a relative --binary is a usage error (exit 2)', () async {
      final StringBuffer err = StringBuffer();
      final runner = _FakeRunner();
      final int code = await _cli(
        runner: runner,
        home: temp.path,
        platform: ServicePlatform.linux,
        err: err,
      ).run(<String>['service', 'install', '--binary', 'alterione']);

      expect(code, ExitCode.usage);
      expect(err.toString(), contains('--binary must be an absolute path'));
      expect(
        File('${temp.path}/.config/systemd/user/$systemdUnitFileName')
            .existsSync(),
        isFalse,
      );
      expect(runner.commands, isEmpty);
    });

    test('an empty --binary is a usage error (exit 2)', () async {
      final runner = _FakeRunner();
      final int code = await _cli(
        runner: runner,
        home: temp.path,
        platform: ServicePlatform.linux,
      ).run(<String>['service', 'install', '--binary', '']);

      expect(code, ExitCode.usage);
      expect(runner.commands, isEmpty);
    });

    test('no flag keeps the bare alterione serve', () async {
      final runner = _FakeRunner();
      final int code = await _cli(
        runner: runner,
        home: temp.path,
        platform: ServicePlatform.linux,
      ).run(<String>['service', 'install']);

      expect(code, ExitCode.success);
      final String unit = File(
        '${temp.path}/.config/systemd/user/$systemdUnitFileName',
      ).readAsStringSync();
      expect(unit, contains('ExecStart=alterione serve'));
    });

    test('macOS plist appends serve to the binary', () async {
      final runner = _FakeRunner();
      final int code =
          await _cli(
            runner: runner,
            home: temp.path,
            platform: ServicePlatform.macos,
          ).run(<String>[
            'service',
            'install',
            '--binary',
            '/opt/alterione/bin/alterione',
          ]);

      expect(code, ExitCode.success);
      final String plist = File(
        '${temp.path}/Library/LaunchAgents/$launchdPlistFileName',
      ).readAsStringSync();
      expect(plist, contains('<string>/opt/alterione/bin/alterione</string>'));
      expect(plist, contains('<string>serve</string>'));
    });

    test('Windows /TR appends serve to the binary', () async {
      final runner = _FakeRunner();
      final int code =
          await _cli(
            runner: runner,
            home: temp.path,
            platform: ServicePlatform.windows,
          ).run(<String>[
            'service',
            'install',
            '--binary',
            '/opt/alterione/bin/alterione',
          ]);

      expect(code, ExitCode.success);
      expect(runner.commands.single.last, '/opt/alterione/bin/alterione serve');
    });

    test('a Windows drive-letter --binary is accepted', () async {
      final runner = _FakeRunner();
      final int code =
          await _cli(
            runner: runner,
            home: temp.path,
            platform: ServicePlatform.windows,
          ).run(<String>[
            'service',
            'install',
            '--binary',
            r'C:\path\to\alterione.exe',
          ]);

      expect(code, ExitCode.success);
      expect(runner.commands.single.last, r'C:\path\to\alterione.exe serve');
    });

    test('a Windows UNC --binary is accepted', () async {
      final runner = _FakeRunner();
      final int code =
          await _cli(
            runner: runner,
            home: temp.path,
            platform: ServicePlatform.windows,
          ).run(<String>[
            'service',
            'install',
            '--binary',
            r'\\server\share\alterione.exe',
          ]);

      expect(code, ExitCode.success);
      expect(
        runner.commands.single.last,
        r'\\server\share\alterione.exe serve',
      );
    });

    test('a Windows drive-relative --binary is rejected', () async {
      final runner = _FakeRunner();
      final int code = await _cli(
        runner: runner,
        home: temp.path,
        platform: ServicePlatform.windows,
      ).run(<String>['service', 'install', '--binary', r'C:alterione.exe']);

      expect(code, ExitCode.usage);
      expect(runner.commands, isEmpty);
    });

    test('a Windows path is rejected on Linux (relative there)', () async {
      final runner = _FakeRunner();
      final int code =
          await _cli(
            runner: runner,
            home: temp.path,
            platform: ServicePlatform.linux,
          ).run(<String>[
            'service',
            'install',
            '--binary',
            r'C:\path\to\alterione.exe',
          ]);

      expect(code, ExitCode.usage);
      expect(runner.commands, isEmpty);
    });
  });
}

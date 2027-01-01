// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `alterione service` command (docs/spec/clients-cli.md, section 19;
/// docs/spec/deployment.md, sections 18.5–18.7; ADR-0009, T20).
///
/// The service registration is a manual gate: the command writes the platform
/// unit file and builds the enable/disable command line, then runs it through an
/// injected [CommandRunner], so these tests assert the unit content and the
/// command shape without ever invoking `systemctl`/`launchctl`/`schtasks`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:test/test.dart';

/// A [CommandRunner] that records the commands it is asked to run and returns
/// a fixed [CommandResult].
final class _FakeRunner({final int exitCode = 0, final String stderr = ''})
    implements CommandRunner {
  final List<List<String>> commands = <List<String>>[];

  @override
  Future<CommandResult> run(List<String> command) async {
    commands.add(command);
    return CommandResult(exitCode: exitCode, stdout: '', stderr: stderr);
  }
}

/// A [ClientBuilder] that fails the test if the service command opens a client
/// (it must not talk to the daemon).
ClientBuilder _noClient() =>
    (Uri baseUrl, {String? token}) =>
        throw StateError('service must not open a client');

ServiceCommand _command({
  required ServiceAction action,
  required ServicePlatform platform,
  required CommandRunner runner,
  String? home,
  String systemdSystemDir = defaultSystemdSystemDir,
  bool? isRoot,
  String mode = 'local',
  String serveCommand = defaultServeCommand,
  bool json = false,
  StringSink? out,
  StringSink? err,
}) => ServiceCommand(
  io: CliIo(out: out ?? StringBuffer(), err: err ?? StringBuffer()),
  baseUrl: Uri.parse('http://127.0.0.1:4242'),
  token: null,
  buildClient: _noClient(),
  action: action,
  platform: platform,
  runner: runner,
  home: home,
  mode: mode,
  serveCommand: serveCommand,
  systemdSystemDir: systemdSystemDir,
  isRoot: isRoot,
  jsonOutput: json,
);

void main() {
  group('service install (Windows)', () {
    test('builds the schtasks logon command line', () async {
      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.windows,
        runner: runner,
      ).execute();

      expect(code, ExitCode.success);
      expect(runner.commands, hasLength(1));
      expect(runner.commands.single, <String>[
        'schtasks',
        '/Create',
        '/TN',
        'AlteriOne',
        '/SC',
        'ONLOGON',
        '/RL',
        'LIMITED',
        '/F',
        '/TR',
        'alterione serve',
      ]);
    });

    test('/TR carries an absolute binary serve command', () async {
      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.windows,
        runner: runner,
        serveCommand: '/opt/alterione/bin/alterione serve',
      ).execute();

      expect(code, ExitCode.success);
      expect(runner.commands.single.last, '/opt/alterione/bin/alterione serve');
    });

    test('a failed registration exits non-zero', () async {
      final runner = _FakeRunner(exitCode: 1, stderr: 'access denied');
      final StringBuffer err = StringBuffer();
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.windows,
        runner: runner,
        err: err,
      ).execute();

      expect(code, ExitCode.failure);
      expect(err.toString(), contains('access denied'));
    });
  });

  group('service uninstall (Windows)', () {
    test('builds the schtasks delete command line', () async {
      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.uninstall,
        platform: ServicePlatform.windows,
        runner: runner,
      ).execute();

      expect(code, ExitCode.success);
      expect(runner.commands.single, <String>[
        'schtasks',
        '/Delete',
        '/TN',
        'AlteriOne',
        '/F',
      ]);
    });
  });

  group('service status (Windows)', () {
    test('builds the schtasks query command line', () async {
      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.status,
        platform: ServicePlatform.windows,
        runner: runner,
      ).execute();

      expect(code, ExitCode.success);
      expect(runner.commands.single, <String>[
        'schtasks',
        '/Query',
        '/TN',
        'AlteriOne',
      ]);
    });

    test('a missing task is reported but exits success', () async {
      final runner = _FakeRunner(exitCode: 1);
      final StringBuffer out = StringBuffer();
      final int code = await _command(
        action: ServiceAction.status,
        platform: ServicePlatform.windows,
        runner: runner,
        out: out,
      ).execute();

      expect(code, ExitCode.success);
      expect(out.toString(), contains('not installed'));
    });
  });

  group('service install (Linux, systemd user unit)', () {
    late Directory temp;
    late String home;
    late Directory systemTemp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('alterione_svc');
      home = temp.path;
      systemTemp = Directory.systemTemp.createTempSync('alterione_sys');
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
      if (systemTemp.existsSync()) systemTemp.deleteSync(recursive: true);
    });

    test(
      'writes the local unit and enables it with systemctl --user',
      () async {
        final runner = _FakeRunner();
        final int code = await _command(
          action: ServiceAction.install,
          platform: ServicePlatform.linux,
          runner: runner,
          home: home,
        ).execute();

        expect(code, ExitCode.success);
        final String unitPath =
            '$home/.config/systemd/user/$systemdUnitFileName';
        final String unit = File(unitPath).readAsStringSync();
        // Section 18.5: WantedBy=default.target, Restart, TimeoutStopSec=30.
        expect(unit, contains('WantedBy=default.target'));
        expect(unit, contains('Restart=on-failure'));
        expect(unit, contains('TimeoutStopSec=30'));
        expect(unit, contains('ExecStart=alterione serve'));
        // Local unit never runs as a dedicated user.
        expect(unit, isNot(contains('User=alterione')));
        expect(runner.commands.single, <String>[
          'systemctl',
          '--user',
          'enable',
          unitPath,
        ]);
        // Non-root assertion: no sudo/root anywhere in the generated commands.
        expect(runner.commands.single, isNot(contains('sudo')));
        expect(runner.commands.single.join(' '), isNot(contains('root')));
        // Fresh host: the ReadWritePaths= directories exist before start.
        for (final String dir in <String>[
          '$home/.local/share/alterione',
          '$home/.config/alterione',
          '$home/.cache/alterione',
        ]) {
          expect(Directory(dir).existsSync(), isTrue, reason: dir);
        }
      },
    );

    test(
      'a fresh home regression: install works when app dirs do not exist',
      () async {
        final String fresh = '${temp.path}/fresh';
        final runner = _FakeRunner();
        final int code = await _command(
          action: ServiceAction.install,
          platform: ServicePlatform.linux,
          runner: runner,
          home: fresh,
        ).execute();

        expect(code, ExitCode.success);
        expect(Directory('$fresh/.local/share/alterione').existsSync(), isTrue);
        expect(Directory('$fresh/.config/alterione').existsSync(), isTrue);
        expect(Directory('$fresh/.cache/alterione').existsSync(), isTrue);
        final String unit = File(
          '$fresh/.config/systemd/user/$systemdUnitFileName',
        ).readAsStringSync();
        expect(unit, contains('ExecStart=alterione serve'));
      },
    );

    test(
      'a file at an app directory path fails without writing the unit',
      () async {
        final StringBuffer err = StringBuffer();
        final runner = _FakeRunner();
        Directory('$home/.cache').createSync(recursive: true);
        File('$home/.cache/alterione').writeAsStringSync('not a directory');

        final int code = await _command(
          action: ServiceAction.install,
          platform: ServicePlatform.linux,
          runner: runner,
          home: home,
          err: err,
        ).execute();

        expect(code, ExitCode.failure);
        expect(err.toString(), contains('cannot create'));
        expect(err.toString(), contains('$home/.cache/alterione'));
        expect(
          File('$home/.config/systemd/user/$systemdUnitFileName').existsSync(),
          isFalse,
        );
        expect(runner.commands, isEmpty);
      },
    );

    test('--binary serve command is written into ExecStart', () async {
      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.linux,
        runner: runner,
        home: home,
        serveCommand: '/opt/alterione/bin/alterione serve',
      ).execute();

      expect(code, ExitCode.success);
      final String unit = File(
        '$home/.config/systemd/user/$systemdUnitFileName',
      ).readAsStringSync();
      expect(unit, contains('ExecStart=/opt/alterione/bin/alterione serve'));
    });

    test('writes the remote unit to the absolute system dir and enables it '
        'system-wide', () async {
      final runner = _FakeRunner();
      final String systemDir = '${systemTemp.path}/etc/systemd/system';
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.linux,
        runner: runner,
        home: home,
        mode: 'remote',
        systemdSystemDir: systemDir,
        isRoot: true,
      ).execute();

      expect(code, ExitCode.success);
      // The remote unit is a system unit under the absolute system dir
      // (section 18.6), never under $HOME.
      final String unitPath = '$systemDir/$systemdUnitFileName';
      final String unit = File(unitPath).readAsStringSync();
      expect(unit, contains('User=alterione'));
      expect(unit, contains('WantedBy=multi-user.target'));
      // System scope: `systemctl enable` without `--user`.
      expect(runner.commands.single, <String>['systemctl', 'enable', unitPath]);
      expect(runner.commands.single, isNot(contains('--user')));
      expect(runner.commands.single, isNot(contains('sudo')));
      // Nothing is written under the user home.
      expect(
        File('$home/etc/systemd/system/$systemdUnitFileName').existsSync(),
        isFalse,
      );
    });

    test(
      'remote install without root reports an error and exits non-zero',
      () async {
        final runner = _FakeRunner();
        final StringBuffer err = StringBuffer();
        final String systemDir = '${systemTemp.path}/etc/systemd/system';
        final int code = await _command(
          action: ServiceAction.install,
          platform: ServicePlatform.linux,
          runner: runner,
          home: home,
          mode: 'remote',
          systemdSystemDir: systemDir,
          isRoot: false,
          err: err,
        ).execute();

        expect(code, ExitCode.failure);
        expect(err.toString().toLowerCase(), contains('root'));
        // No unit is written and no command is run.
        expect(runner.commands, isEmpty);
        expect(File('$systemDir/$systemdUnitFileName').existsSync(), isFalse);
      },
    );

    test(
      'remote uninstall disables the system unit and removes the file',
      () async {
        final String systemDir = '${systemTemp.path}/etc/systemd/system';
        final install = _FakeRunner();
        await _command(
          action: ServiceAction.install,
          platform: ServicePlatform.linux,
          runner: install,
          home: home,
          mode: 'remote',
          systemdSystemDir: systemDir,
          isRoot: true,
        ).execute();
        final String unitPath = '$systemDir/$systemdUnitFileName';
        expect(File(unitPath).existsSync(), isTrue);

        final runner = _FakeRunner();
        final int code = await _command(
          action: ServiceAction.uninstall,
          platform: ServicePlatform.linux,
          runner: runner,
          home: home,
          mode: 'remote',
          systemdSystemDir: systemDir,
          isRoot: true,
        ).execute();

        expect(code, ExitCode.success);
        // System scope: `systemctl disable` without `--user`.
        expect(runner.commands.single, <String>[
          'systemctl',
          'disable',
          systemdUnitFileName,
        ]);
        expect(runner.commands.single, isNot(contains('--user')));
        expect(File(unitPath).existsSync(), isFalse);
      },
    );

    test('status reports installed after install', () async {
      final install = _FakeRunner();
      await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.linux,
        runner: install,
        home: home,
      ).execute();

      final StringBuffer out = StringBuffer();
      final statusRunner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.status,
        platform: ServicePlatform.linux,
        runner: statusRunner,
        home: home,
        out: out,
      ).execute();

      expect(code, ExitCode.success);
      expect(out.toString(), contains('installed'));
      expect(statusRunner.commands, isEmpty);
    });

    test('uninstall disables the unit and removes the file', () async {
      final install = _FakeRunner();
      await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.linux,
        runner: install,
        home: home,
      ).execute();
      final String unitPath = '$home/.config/systemd/user/$systemdUnitFileName';
      expect(File(unitPath).existsSync(), isTrue);

      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.uninstall,
        platform: ServicePlatform.linux,
        runner: runner,
        home: home,
      ).execute();

      expect(code, ExitCode.success);
      expect(runner.commands.single, <String>[
        'systemctl',
        '--user',
        'disable',
        systemdUnitFileName,
      ]);
      expect(runner.commands.single, isNot(contains('sudo')));
      expect(File(unitPath).existsSync(), isFalse);
    });

    test('status reports not installed on a clean home', () async {
      final runner = _FakeRunner();
      final StringBuffer out = StringBuffer();
      final int code = await _command(
        action: ServiceAction.status,
        platform: ServicePlatform.linux,
        runner: runner,
        home: home,
        out: out,
      ).execute();

      expect(code, ExitCode.success);
      expect(out.toString().toLowerCase(), contains('not installed'));
      expect(runner.commands, isEmpty);
    });
  });

  group('service install (macOS, launchd LaunchAgent)', () {
    late Directory temp;
    late String home;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('alterione_svc');
      home = temp.path;
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test(
      'writes the plist with KeepAlive and loads it with launchctl',
      () async {
        final runner = _FakeRunner();
        final int code = await _command(
          action: ServiceAction.install,
          platform: ServicePlatform.macos,
          runner: runner,
          home: home,
        ).execute();

        expect(code, ExitCode.success);
        final String plistPath =
            '$home/Library/LaunchAgents/$launchdPlistFileName';
        final String plist = File(plistPath).readAsStringSync();
        expect(plist, contains('<key>KeepAlive</key>'));
        expect(plist, contains('<key>RunAtLoad</key>'));
        expect(plist, contains('<string>alterione</string>'));
        expect(plist, contains('<string>serve</string>'));
        expect(runner.commands.single, <String>[
          'launchctl',
          'load',
          '-w',
          plistPath,
        ]);
        expect(runner.commands.single, isNot(contains('sudo')));
      },
    );

    test('plist carries an absolute binary serve command', () async {
      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.macos,
        runner: runner,
        home: home,
        serveCommand: '/opt/alterione/bin/alterione serve',
      ).execute();

      expect(code, ExitCode.success);
      final String plist = File(
        '$home/Library/LaunchAgents/$launchdPlistFileName',
      ).readAsStringSync();
      expect(plist, contains('<string>/opt/alterione/bin/alterione</string>'));
      expect(plist, contains('<string>serve</string>'));
    });

    test('uninstall unloads the plist and removes the file', () async {
      final install = _FakeRunner();
      await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.macos,
        runner: install,
        home: home,
      ).execute();
      final String plistPath =
          '$home/Library/LaunchAgents/$launchdPlistFileName';
      expect(File(plistPath).existsSync(), isTrue);

      final runner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.uninstall,
        platform: ServicePlatform.macos,
        runner: runner,
        home: home,
      ).execute();

      expect(code, ExitCode.success);
      expect(runner.commands.single, <String>[
        'launchctl',
        'unload',
        '-w',
        plistPath,
      ]);
      expect(File(plistPath).existsSync(), isFalse);
    });

    test('status reports installed after install', () async {
      final install = _FakeRunner();
      await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.macos,
        runner: install,
        home: home,
      ).execute();

      final StringBuffer out = StringBuffer();
      final statusRunner = _FakeRunner();
      final int code = await _command(
        action: ServiceAction.status,
        platform: ServicePlatform.macos,
        runner: statusRunner,
        home: home,
        out: out,
      ).execute();

      expect(code, ExitCode.success);
      expect(out.toString(), contains('installed'));
      expect(statusRunner.commands, isEmpty);
    });
  });

  group('unsupported platform', () {
    test('reports and exits 0 without running anything', () async {
      final runner = _FakeRunner();
      final StringBuffer out = StringBuffer();
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.unsupported,
        runner: runner,
        out: out,
      ).execute();

      expect(code, ExitCode.success);
      expect(out.toString().toLowerCase(), contains('not supported'));
      expect(runner.commands, isEmpty);
    });

    test('--json reports the unsupported platform as JSON', () async {
      final runner = _FakeRunner();
      final StringBuffer out = StringBuffer();
      final int code = await _command(
        action: ServiceAction.install,
        platform: ServicePlatform.unsupported,
        runner: runner,
        json: true,
        out: out,
      ).execute();

      expect(code, ExitCode.success);
      final Object? decoded = jsonDecode(out.toString());
      final Map<String, Object?> object = decoded! as Map<String, Object?>;
      expect(object['supported'], isFalse);
      expect(runner.commands, isEmpty);
    });
  });
}

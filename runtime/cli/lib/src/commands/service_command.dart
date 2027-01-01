// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// `alterione service install | uninstall | status` — register, remove, or
/// query the service that runs `alterione serve` (docs/spec/clients-cli.md,
/// section 19; docs/spec/deployment.md, sections 18.5–18.7; ADR-0009, T20).
///
/// The command is a pure generator: it writes the platform unit file and builds
/// the enable/disable command line, then runs that line through an injected
/// [runner]. It never imports the core. A local Linux install is a systemd user
/// unit (`systemctl --user`); a remote install is a system unit under
/// `/etc/systemd/system` and requires root. macOS uses a launchd LaunchAgent
/// (`launchctl`), and Windows the Task Scheduler logon task (`schtasks`).
library;

import 'dart:convert';
import 'dart:io';

import '../command.dart';
import '../exit_code.dart';

/// The action a [ServiceCommand] performs.
enum ServiceAction {
  /// Register the service.
  install,

  /// Remove the service.
  uninstall,

  /// Query whether the service is installed.
  status,
}

/// The platform a [ServiceCommand] targets.
enum ServicePlatform {
  /// Linux: a systemd user unit.
  linux,

  /// macOS: a launchd LaunchAgent.
  macos,

  /// Windows: a Task Scheduler logon task.
  windows,

  /// Any other platform: the command reports and exits successfully.
  unsupported,
}

/// The result of an external command.
final class CommandResult {
  /// Creates a result from [exitCode] and the captured [stdout] and [stderr].
  const new({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  /// The process exit code; `0` is success.
  final int exitCode;

  /// Standard output as text.
  final String stdout;

  /// Standard error as text.
  final String stderr;
}

/// Runs an external command.
///
/// Injectable so a test asserts the enable/disable command line without
/// invoking it: the service registration is a manual gate (T20) and must never
/// run in CI.
abstract interface class CommandRunner {
  /// Runs [command] (the executable followed by its arguments).
  Future<CommandResult> run(List<String> command);
}

/// The real [CommandRunner] over [Process.run].
final class ProcessCommandRunner implements CommandRunner {
  /// Creates the runner.
  const new();

  @override
  Future<CommandResult> run(List<String> command) async {
    final result = await Process.run(command.first, command.sublist(1));
    return CommandResult(
      exitCode: result.exitCode,
      stdout: result.stdout.toString(),
      stderr: result.stderr.toString(),
    );
  }
}

/// The default name of the Task Scheduler task.
const String defaultTaskName = 'AlteriOne';

/// The default command the service runs.
const String defaultServeCommand = 'alterione serve';

/// The file name of the systemd unit under the user unit directory.
const String systemdUnitFileName = 'alterione.service';

/// The default absolute system unit directory for a remote (system-scope)
/// install. A test points [ServiceCommand.systemdSystemDir] at a temp dir.
const String defaultSystemdSystemDir = '/etc/systemd/system';

/// The file name of the launchd LaunchAgent under `~/Library/LaunchAgents`.
const String launchdPlistFileName = 'com.alterione.daemon.plist';

/// The manual checklist a Windows owner follows to verify the logon task.
///
/// The registration itself is a manual gate (T20): `schtasks` cannot run in
/// CI, so [ServiceCommand] builds the command line and the owner runs it. This
/// text is printed by `alterione service --help` and recorded in
/// `docs/spec/deployment.md` section 18.7.
const String serviceManualChecklist = '''
Windows logon task (manual gate, T20):
  1. Build or install the alterione binary and pass its full path with
     `--binary <path>` (absolute), or put it on PATH.
  2. Run `alterione service install --binary C:\\path\\to\\alterione.exe`. It calls:
       schtasks /Create /TN AlteriOne /SC ONLOGON /RL LIMITED /F /TR "C:\\path\\to\\alterione.exe serve"
  3. `alterione service status` queries the task; `alterione service uninstall`
     removes it.
  4. Log off and on again; the task starts `alterione serve` with your
     privileges. Confirm with `alterione status`.
  5. Stop without SIGTERM: the daemon listens on a local IPC endpoint
     (section 18.7); connect to it to trigger the graceful shutdown.

Linux (systemd):
  1. Run `alterione service install` (add `--binary /absolute/path/to/alterione`
     when the binary is not on the unit's PATH). It creates the three app
     directories, writes ~/.config/systemd/user/alterione.service, and runs
     `systemctl --user enable`. It never runs as root.
  2. `alterione service status` queries the unit; `alterione service uninstall`
     disables it and removes the file.
  3. In remote mode the unit is a system unit at
     /etc/systemd/system/alterione.service with `User=alterione` and
     `WantedBy=multi-user.target` (section 18.6); it is enabled with
     `systemctl enable` (no --user) and requires root. The dedicated user is
     created by the owner, not by this command. The app directories stay
     owner-created in remote mode.

macOS (launchd LaunchAgent):
  1. Run `alterione service install` (add `--binary /absolute/path/to/alterione`
     when the binary is not on PATH). It writes
     ~/Library/LaunchAgents/com.alterione.daemon.plist and runs
     `launchctl load -w`.
  2. `alterione service status` reports the plist; `alterione service uninstall`
     unloads it and removes the file.
''';

/// Registers, removes, or queries the service that runs `alterione serve`.
///
/// The command only writes the platform unit file and builds the enable/disable
/// command line, then runs it through the injected [runner]; it never imports
/// the core. A remote install is a system unit and requires root. On an
/// unsupported platform it reports and exits successfully instead of crashing.
final class ServiceCommand extends Command {
  /// Creates the service command.
  const new({
    required super.io,
    required super.baseUrl,
    required super.token,
    required super.buildClient,
    required this.action,
    required this.platform,
    required this.runner,
    this.home,
    this.mode = 'local',
    this.taskName = defaultTaskName,
    this.serveCommand = defaultServeCommand,
    this.systemdSystemDir = defaultSystemdSystemDir,
    this.isRoot,
    super.jsonOutput,
  });

  /// The action to perform.
  final ServiceAction action;

  /// The target platform.
  final ServicePlatform platform;

  /// Runs the enable/disable command line; injectable so a test never invokes
  /// it.
  final CommandRunner runner;

  /// The user home directory the unit paths hang under. Defaults to the
  /// process home when `null`.
  final String? home;

  /// The deployment mode: `local` (default) or `remote`
  /// (docs/spec/deployment.md, section 18.6). Remote selects the system unit
  /// (`User=alterione`, `WantedBy=multi-user.target`) and requires root.
  final String mode;

  /// The Task Scheduler task name (Windows).
  final String taskName;

  /// The command line the service runs.
  final String serveCommand;

  /// The absolute system unit directory a remote install writes to. Defaults
  /// to [defaultSystemdSystemDir]; a test points it at a temporary directory.
  final String systemdSystemDir;

  /// Whether the process runs as root. When `null` it is derived from the
  /// process environment. A remote install requires root.
  final bool? isRoot;

  bool get _remote => mode == 'remote';

  bool get _root {
    final bool? injected = isRoot;
    if (injected != null) return injected;
    return Platform.environment['USER'] == 'root';
  }

  String get _homeDir {
    final String? h = home;
    if (h != null && h.isNotEmpty) return h;
    final Map<String, String> env = Platform.environment;
    return env['HOME'] ?? env['USERPROFILE'] ?? '';
  }

  @override
  Future<int> execute() => guarded(() async {
    switch (platform) {
      case ServicePlatform.windows:
        return await _runWindows();
      case ServicePlatform.linux:
        return await _runLinux();
      case ServicePlatform.macos:
        return await _runMacos();
      case ServicePlatform.unsupported:
        return _reportUnsupported();
    }
  });

  Future<int> _runWindows() async {
    final result = await runner.run(_windowsCommand());
    return _reportWindows(result);
  }

  Future<int> _runLinux() async {
    final String unitPath = _join(_systemdUnitDir(), systemdUnitFileName);
    switch (action) {
      case ServiceAction.install:
        if (_remote && !_root) return _reportRemoteNeedsRoot();
        if (!_remote && !_ensureLinuxDirectories()) return ExitCode.failure;
        final bool written = _write(unitPath, _systemdUnit());
        if (!written) return ExitCode.failure;
        final result = await runner.run(<String>[
          'systemctl',
          if (!_remote) '--user',
          'enable',
          unitPath,
        ]);
        return _reportUnit(result, unitPath);
      case ServiceAction.uninstall:
        if (_remote && !_root) return _reportRemoteNeedsRoot();
        final result = await runner.run(<String>[
          'systemctl',
          if (!_remote) '--user',
          'disable',
          systemdUnitFileName,
        ]);
        _delete(unitPath);
        return _reportUnit(result, unitPath);
      case ServiceAction.status:
        return _statusUnit(unitPath);
    }
  }

  Future<int> _runMacos() async {
    final String plistPath = _join(_launchdAgentDir(), launchdPlistFileName);
    switch (action) {
      case ServiceAction.install:
        final bool written = _write(plistPath, _launchdPlist());
        if (!written) return ExitCode.failure;
        final result = await runner.run(<String>[
          'launchctl',
          'load',
          '-w',
          plistPath,
        ]);
        return _reportUnit(result, plistPath);
      case ServiceAction.uninstall:
        final result = await runner.run(<String>[
          'launchctl',
          'unload',
          '-w',
          plistPath,
        ]);
        _delete(plistPath);
        return _reportUnit(result, plistPath);
      case ServiceAction.status:
        return _statusUnit(plistPath);
    }
  }

  String _systemdUnitDir() =>
      _remote ? systemdSystemDir : _join(_homeDir, '.config/systemd/user');

  /// Creates the three app directories the unit lists in `ReadWritePaths=`.
  ///
  /// `ReadWritePaths=` requires the paths to exist at start; on a fresh host
  /// they do not, so the unit fails with `status=226/NAMESPACE`. A remote unit
  /// is left to the owner to provision (section 18.6).
  bool _ensureLinuxDirectories() {
    for (final String dir in <String>[
      _join(_homeDir, '.local/share/alterione'),
      _join(_homeDir, '.config/alterione'),
      _join(_homeDir, '.cache/alterione'),
    ]) {
      try {
        Directory(dir).createSync(recursive: true);
      } on Object catch (error) {
        io.err.writeln('service: cannot create $dir: $error');
        return false;
      }
    }
    return true;
  }

  String _launchdAgentDir() => _join(_homeDir, 'Library/LaunchAgents');

  /// The `alterione.service` systemd unit (section 18.5 for local, section
  /// 18.6 for remote).
  String _systemdUnit() {
    final String wantedBy = _remote ? 'multi-user.target' : 'default.target';
    final String userLine = _remote ? 'User=alterione\n' : '';
    return '[Unit]\n'
        'Description=AlteriOne daemon\n'
        'After=network-online.target\n'
        '\n'
        '[Service]\n'
        '$userLine'
        // The unit runs the serve command; `--binary` supplies an absolute
        // path to avoid PATH dependence (matches the Windows "on PATH" note).
        'ExecStart=$serveCommand\n'
        'Restart=on-failure\n'
        'RestartSec=3\n'
        'TimeoutStopSec=30\n'
        'MemoryMax=2G\n'
        'NoNewPrivileges=yes\n'
        'ProtectSystem=strict\n'
        'ReadWritePaths=%h/.local/share/alterione %h/.config/alterione '
        '%h/.cache/alterione\n'
        'PrivateTmp=yes\n'
        '\n'
        '[Install]\n'
        'WantedBy=$wantedBy\n';
  }

  /// The `com.alterione.daemon.plist` launchd LaunchAgent (section 18.5,
  /// `KeepAlive`).
  String _launchdPlist() {
    final List<String> arguments = serveCommand.split(' ');
    final String program = arguments.first;
    final String rest = arguments.length > 1
        ? '    <string>${arguments.sublist(1).join('</string>\n    <string>')}'
              '</string>\n'
        : '';
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
        '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0">\n'
        '<dict>\n'
        '  <key>Label</key>\n'
        '  <string>com.alterione.daemon</string>\n'
        '  <key>ProgramArguments</key>\n'
        '  <array>\n'
        '    <string>$program</string>\n'
        '$rest'
        '  </array>\n'
        '  <key>KeepAlive</key>\n'
        '  <true/>\n'
        '  <key>RunAtLoad</key>\n'
        '  <true/>\n'
        '</dict>\n'
        '</plist>\n';
  }

  /// The `schtasks` command line for the selected [action] (Windows).
  ///
  /// * install: `/Create` with `/SC ONLOGON`, the [taskName], and the
  ///   [serveCommand] to run at logon.
  /// * uninstall: `/Delete` the [taskName].
  /// * status: `/Query` the [taskName].
  List<String> _windowsCommand() {
    switch (action) {
      case ServiceAction.install:
        return <String>[
          'schtasks',
          '/Create',
          '/TN',
          taskName,
          '/SC',
          'ONLOGON',
          '/RL',
          'LIMITED',
          '/F',
          '/TR',
          serveCommand,
        ];
      case ServiceAction.uninstall:
        return <String>['schtasks', '/Delete', '/TN', taskName, '/F'];
      case ServiceAction.status:
        return <String>['schtasks', '/Query', '/TN', taskName];
    }
  }

  int _reportUnsupported() {
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'action': action.name,
          'platform': platform.name,
          'supported': false,
          'message': 'service install is not supported on this platform',
        }),
      );
    } else {
      io.out.writeln(
        'service: service install is not supported on this platform; '
        'use Linux (systemd), macOS (launchd), or Windows (schtasks)',
      );
    }
    return ExitCode.success;
  }

  bool _write(String path, String content) {
    try {
      final File file = File(path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
      return true;
    } on Object catch (error) {
      io.err.writeln('service: cannot write $path: $error');
      return false;
    }
  }

  void _delete(String path) {
    final File file = File(path);
    if (file.existsSync()) file.deleteSync();
  }

  int _statusUnit(String path) {
    final bool installed = File(path).existsSync();
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'action': action.name,
          'platform': platform.name,
          'installed': installed,
          'path': path,
        }),
      );
    } else if (installed) {
      io.out.writeln('service: installed ($path)');
    } else {
      io.out.writeln('service: not installed ($path)');
    }
    return ExitCode.success;
  }

  int _reportRemoteNeedsRoot() {
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'action': action.name,
          'platform': platform.name,
          'mode': mode,
          'error': 'remote install requires root',
        }),
      );
    } else {
      io.err.writeln(
        'service: remote ${action.name} requires root; run as root or via sudo',
      );
    }
    return ExitCode.failure;
  }

  int _reportUnit(CommandResult result, String path) {
    final bool ok = result.exitCode == 0;
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'action': action.name,
          'platform': platform.name,
          'path': path,
          'exit_code': result.exitCode,
          'output': ok ? result.stdout : result.stderr,
        }),
      );
    } else if (ok) {
      io.out.writeln('service: ${action.name} ok ($path)');
    } else {
      io.err.writeln(
        'service: ${action.name} failed (${result.exitCode}): '
        '${result.stderr.trim()}',
      );
    }
    return ok ? ExitCode.success : ExitCode.failure;
  }

  int _reportWindows(CommandResult result) {
    final bool ok = result.exitCode == 0;
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'action': action.name,
          'platform': platform.name,
          'task': taskName,
          'exit_code': result.exitCode,
          'output': ok ? result.stdout : result.stderr,
        }),
      );
    } else if (action == ServiceAction.status && !ok) {
      io.out.writeln('service: task "$taskName" is not installed');
    } else if (ok) {
      io.out.writeln('service: ${action.name} ok (task "$taskName")');
    } else {
      io.err.writeln(
        'service: ${action.name} failed (${result.exitCode}): '
        '${result.stderr.trim()}',
      );
    }
    // A status query for a missing task is not an error; a failed install or
    // uninstall is.
    if (action == ServiceAction.status) return ExitCode.success;
    return ok ? ExitCode.success : ExitCode.failure;
  }
}

String _join(String base, String suffix) {
  final String b = base.endsWith('/')
      ? base.substring(0, base.length - 1)
      : base;
  return '$b/$suffix';
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `alterione` command dispatcher.
///
/// Parses the command line with `package:args`, builds the matching command,
/// and returns its exit code (docs/spec/clients-cli.md, section 19). The entry
/// point (`runtime/bin`) reads the token file and the base URL and passes them
/// in; this library never reads the token/config files and never starts a
/// daemon.
library;

import 'dart:io';

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:args/args.dart';

import 'cli_io.dart';
import 'client_builder.dart';
import 'commands/chat_command.dart';
import 'commands/doctor_command.dart';
import 'commands/run_command.dart';
import 'commands/runs_command.dart';
import 'commands/service_command.dart';
import 'commands/status_command.dart';
import 'commands/triggers_command.dart';
import 'commands/watch_command.dart';
import 'exit_code.dart';

/// The platform a [ServiceCommand] targets for the running host.
///
/// Selects the systemd user unit on Linux, the launchd LaunchAgent on macOS,
/// the Task Scheduler logon task on Windows, and reports-and-exits on any other
/// platform (docs/spec/deployment.md, sections 18.5–18.7).
ServicePlatform servicePlatformForHost() {
  if (Platform.isLinux) return ServicePlatform.linux;
  if (Platform.isMacOS) return ServicePlatform.macos;
  if (Platform.isWindows) return ServicePlatform.windows;
  return ServicePlatform.unsupported;
}

final RegExp _windowsDriveRoot = RegExp(r'^[A-Za-z]:[\\/]');

bool _isAbsoluteBinary(String path, ServicePlatform platform) {
  if (path.isEmpty) return false;
  if (platform == ServicePlatform.windows) {
    return path.startsWith('/') ||
        path.startsWith(r'\\') ||
        _windowsDriveRoot.hasMatch(path);
  }
  return path.startsWith('/');
}

/// Parses `alterione` arguments and dispatches to a command.
///
/// [baseUrl] and [token] come from the caller; [stdin] feeds the interactive
/// commands; [clientBuilder] is injectable for tests.
final class AlteriOneCli {
  /// Creates a CLI bound to the daemon at [baseUrl].
  new({
    required this.baseUrl,
    this.token,
    required this.out,
    required this.err,
    this.stdin,
    ClientBuilder? clientBuilder,
    this.serviceHome,
    this.serviceMode = 'local',
    this.servicePlatform,
    this.serviceRunner,
  }) : _buildClient = clientBuilder ?? _defaultClient;

  /// The daemon base URL.
  final Uri baseUrl;

  /// The bearer token, or `null` when the daemon does not require one.
  final String? token;

  /// Lines of standard input for the interactive commands.
  final Stream<String>? stdin;

  /// Standard output sink.
  final StringSink out;

  /// Standard error sink.
  final StringSink err;

  final ClientBuilder _buildClient;

  /// The home directory the `service` command writes units under. The
  /// composition root passes the resolved home; `null` falls back to the
  /// process environment inside [ServiceCommand].
  final String? serviceHome;

  /// The deployment mode the `service` command generates for (`local` or
  /// `remote`; section 18.6).
  final String serviceMode;

  /// The platform the `service` command targets. Defaults to the running host
  /// ([servicePlatformForHost]).
  final ServicePlatform? servicePlatform;

  /// The runner the `service` command uses. Defaults to a real
  /// [ProcessCommandRunner]; a test injects a fake.
  final CommandRunner? serviceRunner;

  CliIo get _io => CliIo(out: out, err: err, stdin: stdin);

  /// Runs the command named by [argv] and returns its exit code.
  Future<int> run(List<String> argv) {
    if (argv.isEmpty) {
      _printUsage();
      return Future<int>.value(ExitCode.usage);
    }
    final String name = argv.first;
    final List<String> rest = argv.length > 1
        ? argv.sublist(1)
        : const <String>[];
    switch (name) {
      case 'status':
        return _runStatus(rest);
      case 'run':
        return _runRun(rest);
      case 'runs':
        return _runRuns(rest);
      case 'chat':
        return _runChat(rest);
      case 'watch':
        return _runWatch(rest);
      case 'doctor':
        return _runDoctor(rest);
      case 'service':
        return _runService(rest);
      case 'triggers':
        return _runTriggers(rest);
      case 'help':
        _printUsage();
        return Future<int>.value(ExitCode.success);
      default:
        err.writeln('unknown command: $name');
        _printUsage();
        return Future<int>.value(ExitCode.usage);
    }
  }

  Future<int> _runStatus(List<String> args) {
    final ArgParser parser = _baseParser();
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) return _help(parser);
    return StatusCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      jsonOutput: results.flag('json'),
    ).execute();
  }

  Future<int> _runRun(List<String> args) {
    final ArgParser parser = _baseParser()
      ..addOption(
        'mode',
        allowed: const <String>['chat', 'task', 'resident'],
        defaultsTo: 'task',
        help: 'run mode',
      )
      ..addOption('profile', help: 'profile to run (defaults to the mode)')
      ..addFlag('follow', help: 'stream events until the run finishes');
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) return _help(parser);
    final String? text = results.rest.isEmpty ? null : results.rest.first;
    if (text == null || text.isEmpty) {
      err.writeln('run: missing text');
      err.writeln(parser.usage);
      return Future<int>.value(ExitCode.usage);
    }
    final String mode = results.option('mode')!;
    return RunCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      text: text,
      mode: mode,
      profile: results.option('profile') ?? mode,
      follow: results.flag('follow'),
      jsonOutput: results.flag('json'),
    ).execute();
  }

  Future<int> _runRuns(List<String> args) {
    final ArgParser parser = _baseParser()
      ..addOption('state', help: 'filter runs by state (ls only)')
      ..addOption('limit', help: 'maximum number of runs (ls only)');
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) return _help(parser);
    final List<String> rest = results.rest;
    final String? sub = rest.isEmpty ? null : rest.first;
    final List<String> tail = rest.length > 1
        ? rest.sublist(1)
        : const <String>[];
    final RunsAction? action = _runsAction(parser, sub, tail, results);
    if (action == null) return Future<int>.value(ExitCode.usage);
    return RunsCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      action: action,
      jsonOutput: results.flag('json'),
    ).execute();
  }

  RunsAction? _runsAction(
    ArgParser parser,
    String? sub,
    List<String> tail,
    ArgResults results,
  ) {
    switch (sub) {
      case 'ls':
        final String? limitText = results.option('limit');
        final int? limit = limitText == null ? null : int.tryParse(limitText);
        if (limitText != null && limit == null) {
          err.writeln('runs ls: --limit must be an integer');
          return null;
        }
        return RunsList(state: results.option('state'), limit: limit);
      case 'show':
        return _requireId(parser, 'show', tail, RunsShow.new);
      case 'cancel':
        return _requireId(parser, 'cancel', tail, RunsCancel.new);
      case 'pause':
        return _requireId(parser, 'pause', tail, RunsPause.new);
      case 'resume':
        return _requireId(parser, 'resume', tail, RunsResume.new);
      case 'checkpoints':
        return _requireId(parser, 'checkpoints', tail, RunsCheckpoints.new);
      case 'restore':
        if (tail.length < 2) {
          err.writeln('runs restore: expected <id> <checkpoint>');
          err.writeln(parser.usage);
          return null;
        }
        return RunsRestore(tail[0], tail[1]);
      default:
        err.writeln(
          'runs: expected ls, show, cancel, pause, resume, '
          'checkpoints, or restore',
        );
        err.writeln(parser.usage);
        return null;
    }
  }

  RunsAction? _requireId(
    ArgParser parser,
    String name,
    List<String> tail,
    RunsAction Function(String id) build,
  ) {
    if (tail.isEmpty) {
      err.writeln('runs $name: missing run id');
      err.writeln(parser.usage);
      return null;
    }
    return build(tail.first);
  }

  Future<int> _runChat(List<String> args) {
    final ArgParser parser = _baseParser()
      ..addOption('profile', defaultsTo: 'chat', help: 'profile for each turn');
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) return _help(parser);
    return ChatCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      profile: results.option('profile')!,
      jsonOutput: results.flag('json'),
    ).execute();
  }

  Future<int> _runWatch(List<String> args) {
    final ArgParser parser = _baseParser();
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) return _help(parser);
    return WatchCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      jsonOutput: results.flag('json'),
    ).execute();
  }

  Future<int> _runDoctor(List<String> args) {
    final ArgParser parser = _baseParser();
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) return _help(parser);
    return DoctorCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      jsonOutput: results.flag('json'),
    ).execute();
  }

  Future<int> _runService(List<String> args) {
    final ArgParser parser = _baseParser()
      ..addOption(
        'binary',
        help:
            'absolute path to the alterione executable '
            '(default alterione on PATH)',
      );
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) {
      out.writeln(parser.usage);
      out.writeln(serviceManualChecklist);
      return Future<int>.value(ExitCode.success);
    }
    final String? binary = results.option('binary');
    final ServicePlatform platform =
        servicePlatform ?? servicePlatformForHost();
    if (binary != null && !_isAbsoluteBinary(binary, platform)) {
      err.writeln('service: --binary must be an absolute path');
      err.writeln(parser.usage);
      return Future<int>.value(ExitCode.usage);
    }
    final String? action = results.rest.isEmpty ? null : results.rest.first;
    final ServiceAction? parsed = _serviceAction(action);
    if (parsed == null) {
      err.writeln('service: expected install, uninstall, or status');
      err.writeln(parser.usage);
      return Future<int>.value(ExitCode.usage);
    }
    return ServiceCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      action: parsed,
      platform: platform,
      runner: serviceRunner ?? const ProcessCommandRunner(),
      home: serviceHome,
      mode: serviceMode,
      serveCommand: binary == null ? defaultServeCommand : '$binary serve',
      jsonOutput: results.flag('json'),
    ).execute();
  }

  static ServiceAction? _serviceAction(String? name) {
    for (final ServiceAction action in ServiceAction.values) {
      if (action.name == name) return action;
    }
    return null;
  }

  Future<int> _runTriggers(List<String> args) {
    final ArgParser parser = _baseParser();
    final ArgResults? results = _parse(parser, args);
    if (results == null) return Future<int>.value(ExitCode.usage);
    if (results.flag('help')) return _help(parser);
    final List<String> rest = results.rest;
    final String? sub = rest.isEmpty ? null : rest.first;
    final List<String> tail = rest.length > 1
        ? rest.sublist(1)
        : const <String>[];
    final TriggersAction? action = _triggersAction(parser, sub, tail);
    if (action == null) return Future<int>.value(ExitCode.usage);
    return TriggersCommand(
      io: _io,
      baseUrl: baseUrl,
      token: token,
      buildClient: _buildClient,
      action: action,
      jsonOutput: results.flag('json'),
    ).execute();
  }

  TriggersAction? _triggersAction(
    ArgParser parser,
    String? sub,
    List<String> tail,
  ) {
    switch (sub) {
      case 'ls':
        return const TriggersList();
      case 'enable':
        return _requireTriggerId(parser, 'enable', tail, TriggersEnable.new);
      case 'disable':
        return _requireTriggerId(parser, 'disable', tail, TriggersDisable.new);
      default:
        err.writeln('triggers: expected ls, enable, or disable');
        err.writeln(parser.usage);
        return null;
    }
  }

  TriggersAction? _requireTriggerId(
    ArgParser parser,
    String name,
    List<String> tail,
    TriggersAction Function(String id) build,
  ) {
    if (tail.isEmpty) {
      err.writeln('triggers $name: missing trigger id');
      err.writeln(parser.usage);
      return null;
    }
    return build(tail.first);
  }

  ArgParser _baseParser() => ArgParser()
    ..addFlag('json', help: 'machine-readable output')
    ..addFlag('help', abbr: 'h', negatable: false, help: 'show usage');

  ArgResults? _parse(ArgParser parser, List<String> args) {
    try {
      return parser.parse(args);
    } on FormatException catch (error) {
      err.writeln(error.message);
      err.writeln(parser.usage);
      return null;
    }
  }

  Future<int> _help(ArgParser parser) {
    out.writeln(parser.usage);
    return Future<int>.value(ExitCode.success);
  }

  void _printUsage() {
    out.writeln('usage: alterione <command> [options]');
    out.writeln(
      'commands: serve, status, run, runs, chat, watch, doctor, service, '
      'triggers',
    );
  }

  static AlteriOneClient _defaultClient(Uri baseUrl, {String? token}) =>
      AlteriOneClient(baseUrl: baseUrl, token: token);
}

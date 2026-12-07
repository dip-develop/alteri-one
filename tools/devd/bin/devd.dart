// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:alteri_one_devd/devd.dart';
import 'package:args/args.dart';

/// The default dev home under the system temporary directory.
final String _defaultHome = '${Directory.systemTemp.path}/alterione-dev';

/// The default daemon port.
const int _defaultPort = 4242;

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'home',
      defaultsTo: _defaultHome,
      help: 'Dev home directory (ALTERIONE_HOME layout).',
    )
    ..addOption(
      'port',
      defaultsTo: '$_defaultPort',
      help: 'Daemon port; 0 binds an ephemeral port.',
    )
    ..addOption(
      'scenario',
      defaultsTo: DevScenario.finalAnswer.flag,
      allowed: DevScenario.values.map((scenario) => scenario.flag),
      help: 'Scripted model behaviour.',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.');

  final ArgResults args;
  try {
    args = parser.parse(arguments);
  } on FormatException catch (error) {
    stderr
      ..writeln('devd: ${error.message}')
      ..writeln(_usage(parser));
    exitCode = 2;
    return;
  }
  if (args.flag('help')) {
    stdout.writeln(_usage(parser));
    return;
  }

  final port = int.tryParse(args.option('port')!);
  if (port == null || port < 0 || port > 65535) {
    stderr.writeln('devd: --port must be an integer in 0..65535');
    exitCode = 2;
    return;
  }

  final DevScenario scenario;
  try {
    scenario = DevScenario.parse(args.option('scenario')!);
  } on ArgumentError catch (error) {
    stderr.writeln('devd: ${error.message}');
    exitCode = 2;
    return;
  }

  final DevHarness harness;
  try {
    harness = await DevHarness.start(
      root: args.option('home')!,
      port: port,
      scenario: scenario,
    );
  } on ConfigurationException catch (error) {
    stderr.writeln('devd: ${error.message}');
    exitCode = 5;
    return;
  } on StateError catch (error) {
    stderr.writeln('devd: ${error.message}');
    exitCode = 1;
    return;
  }

  stdout
    ..writeln('alterione_home: ${harness.home.root}')
    ..writeln('base_url: ${harness.baseUrl}')
    ..writeln('token_file: ${harness.tokenFile}')
    ..writeln('token: ${harness.token}')
    ..writeln('scenario: ${scenario.flag}')
    ..writeln()
    ..writeln(harness.flutterRunCommand);

  // SIGINT is the normal stop: run the section 18.2 shutdown and wait for it
  // so the lock file and the Hive boxes are released before the process exits.
  final subscription = ProcessSignal.sigint.watch().listen((_) {
    unawaited(harness.stop());
  });
  await harness.daemon.stopped;
  await subscription.cancel();
  stdout.writeln('devd: stopped');
}

String _usage(ArgParser parser) =>
    'Usage: dart run tools/devd/bin/devd.dart '
    '[options]\n\n${parser.usage}\n\n'
    'Scenarios: final (one answer), slow (delays, then answers), '
    'approval (requests the demo write tool and waits for an approval).';

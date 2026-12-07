// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// `tools/devd` harness test: a real daemon with the scripted model is reached
/// by a real [AlteriOneClient], exactly as the Flutter client will be.
library;

import 'dart:io';

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_devd/devd.dart';
import 'package:test/test.dart';

const Duration _pollTimeout = Duration(seconds: 20);

void main() {
  group('devd harness', () {
    late Directory temp;
    late DevHarness harness;
    late AlteriOneClient client;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('alterione_devd_test_');
      harness = await DevHarness.start(
        root: temp.path,
        port: 0,
        scenario: DevScenario.finalAnswer,
      );
      client = AlteriOneClient(baseUrl: harness.baseUrl, token: harness.token);
    });

    tearDown(() async {
      client.close();
      await harness.stop();
      if (temp.existsSync()) await temp.delete(recursive: true);
    });

    test(
      'serves info, health, and a run that finishes on the final scenario',
      () async {
        final info = await client.getInfo();
        expect(info.protocolVersion, 1);
        expect(info.capabilities, contains('sse'));
        client.verifyVersion(info);

        expect(await client.health(), 'ok');
        expect(await client.listRuns(), isEmpty);

        final runId = await client.createRun(
          profile: 'assistant',
          input: 'hello',
        );
        final finished = await _awaitFinished(client, runId);
        expect(finished.state, 'completed');
        expect(finished.result, 'devd: final answer');

        final runs = await client.listRuns();
        expect(runs.map((run) => run.id), contains(runId));
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  });

  test('prepareDevHome never overwrites an existing file', () async {
    final temp = await Directory.systemTemp.createTemp('alterione_devd_home_');
    addTearDown(() async {
      if (temp.existsSync()) await temp.delete(recursive: true);
    });

    final first = await prepareDevHome(root: temp.path, port: 4242);
    final config = File(first.configPath);
    final initial = await config.readAsString();
    expect(initial, contains('bind: 127.0.0.1'));
    expect(initial, contains('port: 4242'));
    expect(File(first.profilePath).existsSync(), isTrue);
    final prompt = File('${first.paths.config}/prompts/assistant.prompt');
    expect(prompt.existsSync(), isTrue);
    await prompt.writeAsString('sentinel');

    final second = await prepareDevHome(root: temp.path, port: 9999);
    expect(await File(second.configPath).readAsString(), initial);
    expect(await prompt.readAsString(), 'sentinel');
  });
}

Future<RunView> _awaitFinished(AlteriOneClient client, String runId) async {
  final deadline = DateTime.now().add(_pollTimeout);
  while (DateTime.now().isBefore(deadline)) {
    final run = await client.getRun(runId);
    if (run.state == 'completed' ||
        run.state == 'failed' ||
        run.state == 'cancelled' ||
        run.state == 'interrupted') {
      return run;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('run $runId did not finish within $_pollTimeout');
}

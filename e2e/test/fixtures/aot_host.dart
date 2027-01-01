// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A daemon host for the AOT load e2e, compiled with `dart compile exe`.
///
/// The test host (`dart test`) is the JIT VM, which cannot `Isolate.spawnUri`
/// an AOT snapshot (ADR-0007), so this fixture is compiled ahead of time and
/// run as a subprocess. It deliberately does not use the compiled `alterione`
/// binary: that entry point requires a real LLM provider, while this host
/// starts the real `Daemon` with a scripted fake [LlmPort] and no network.
///
/// The host reads `ALTERIONE_HOME`, prints `serving on <port>` once the server
/// is listening, stops the daemon on SIGTERM, and exits. The e2e drives the
/// extension `:load`/`:unload` routes over HTTP against that port.
library;

import 'dart:async';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';

Future<void> main(List<String> args) async {
  final HomePaths paths = HomePaths.fromEnvironment();
  final daemon = await Daemon.load(
    paths: paths,
    shutdownTimeout: const Duration(seconds: 2),
  );
  await daemon.start(llm: _ScriptedLlm());
  stdout.writeln('serving on ${daemon.port}');
  await stdout.flush();
  await ProcessSignal.sigterm.watch().first;
  await daemon.stop();
}

/// Requests the fixture's `weather__forecast` tool on the first turn and
/// finishes on the second.
///
/// The e2e asserts the tool result through `GET /v1/runs/{id}/transcript`, so
/// the fake only has to drive one agent-loop step against the loaded module.
final class _ScriptedLlm implements LlmPort {
  int _turns = 0;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    _turns++;
    if (_turns == 1) {
      final ToolCall call = ToolCall.valid(
        id: 'call-1',
        name: 'weather__forecast',
        input: <String, Object?>{'city': 'Paris', 'days': 3},
      );
      return Turn('', Message.assistant('', <ToolCall>[call]), <ToolCall>[
        call,
      ]);
    }
    return Turn('done', Message.assistant('done'), const <ToolCall>[]);
  }
}

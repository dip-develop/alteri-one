// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';

import 'demo_tools.dart';

/// The scripted behaviour of the fake model.
enum DevScenario {
  /// One final answer, so a run completes immediately.
  finalAnswer('final'),

  /// Delays, then one final answer, so a loading state is visible.
  slow('slow'),

  /// Requests the demo write tool, which blocks on approval, then answers.
  approval('approval');

  const new(this.flag);

  /// The value the `--scenario` flag accepts.
  final String flag;

  /// Parses a [flag]; throws [ArgumentError] for an unknown value.
  static DevScenario parse(String value) {
    for (final scenario in values) {
      if (scenario.flag == value) return scenario;
    }
    throw ArgumentError.value(
      value,
      'scenario',
      'expected one of ${values.map((scenario) => scenario.flag).join(', ')}',
    );
  }
}

/// A model port with scripted answers, so no `llama-server` is needed.
///
/// It is a [LlmPort] like a real provider: it returns tool requests without
/// running them, and the core's agent loop intercepts the execution
/// (docs/spec/domain.md, section 9). The `approval` scenario asks for
/// [demoWriteToolLlmName]; the response text never varies, which keeps the
/// client screens deterministic during development.
final class ScriptedLlm implements LlmPort {
  new(this.scenario, {this.slowDelay = const Duration(seconds: 2)});

  /// The behaviour to replay.
  final DevScenario scenario;

  /// The delay the `slow` scenario waits before answering.
  final Duration slowDelay;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    switch (scenario) {
      case DevScenario.finalAnswer:
        return _answer('devd: final answer');
      case DevScenario.slow:
        await Future<void>.delayed(slowDelay);
        return _answer('devd: slow answer');
      case DevScenario.approval:
        final answered = messages.any(
          (message) => message.toolResults.isNotEmpty,
        );
        if (answered) return _answer('devd: saved');
        final call = ToolCall.valid(
          id: 'devd-call-1',
          name: demoWriteToolLlmName,
          input: demoWriteToolInput,
        );
        return Turn('', Message.assistant('', [call]), [call]);
    }
  }

  static Turn _answer(String text) =>
      Turn(text, Message.assistant(text), const []);
}

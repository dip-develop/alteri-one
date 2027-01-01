// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// A [LlmPort] driven by [onComplete] and recording the number of calls.
final class _ScriptedLlm implements LlmPort {
  new(this.onComplete);

  final Future<Turn> Function(int call) onComplete;
  int calls = 0;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) {
    calls++;
    return onComplete(calls);
  }
}

/// A [LlmPort] whose calls never complete, so only a timeout can end them.
final class _NeverLlm implements LlmPort {
  int calls = 0;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) {
    calls++;
    return Completer<Turn>().future;
  }
}

Future<Turn> _complete(LlmPort llm) => llm.complete(
  messages: const <Message>[],
  tools: const <ToolSpec>[],
  maxOutputTokens: 128,
);

void main() {
  group('TimedLlm', () {
    test('timed cancels a slow call', () async {
      final raw = _NeverLlm();
      final timed = TimedLlm(raw, const Duration(milliseconds: 5));

      await expectLater(
        _complete(timed),
        throwsA(
          isA<LlmUnavailable>()
              .having((error) => error.status, 'status', isNull)
              .having(
                (error) => error.message,
                'message',
                contains('timed out'),
              ),
        ),
      );
      expect(raw.calls, 1);
    });
  });

  group('RetryingLlm', () {
    test(
      'retrying retries an unavailable call and stops at the attempt budget',
      () async {
        final raw = _ScriptedLlm(
          (call) => Future<Turn>.error(
            const LlmUnavailable(503, 'server unavailable'),
          ),
        );
        final retrying = RetryingLlm(raw, attempts: 2);

        await expectLater(_complete(retrying), throwsA(isA<LlmUnavailable>()));
        expect(raw.calls, 3, reason: 'two retries after the first call');
      },
    );

    test('retrying does not retry a malformed reply', () async {
      final malformed = ToolCall.malformed(
        id: 'call-1',
        name: 'ext__echo',
        reason: 'arguments are not valid JSON',
      );
      final turn = Turn('', Message.assistant('', [malformed]), [malformed]);
      final raw = _ScriptedLlm((call) => Future<Turn>.value(turn));
      final retrying = RetryingLlm(raw, attempts: 2);

      final result = await _complete(retrying);

      expect(result, same(turn));
      expect(raw.calls, 1);
    });

    test('retrying does not retry a permanent client failure', () async {
      final raw = _ScriptedLlm(
        (call) => Future<Turn>.error(const LlmUnavailable(400, 'bad request')),
      );
      final retrying = RetryingLlm(raw, attempts: 2);

      await expectLater(_complete(retrying), throwsA(isA<LlmUnavailable>()));
      expect(raw.calls, 1);
    });

    test('retrying does not retry an ordinary error', () async {
      final error = StateError('bug');
      final raw = _ScriptedLlm((call) => Future<Turn>.error(error));
      final retrying = RetryingLlm(raw, attempts: 2);

      await expectLater(_complete(retrying), throwsA(same(error)));
      expect(raw.calls, 1);
    });

    test('attempts zero makes exactly one call', () async {
      final raw = _ScriptedLlm(
        (call) => Future<Turn>.error(const LlmUnavailable(500, 'server error')),
      );
      final retrying = RetryingLlm(raw, attempts: 0);

      await expectLater(_complete(retrying), throwsA(isA<LlmUnavailable>()));
      expect(raw.calls, 1);
    });
  });

  group('RedactingLlm', () {
    test('redacting removes a configured secret and a bearer token', () async {
      final raw = _ScriptedLlm(
        (call) => Future<Turn>.error(
          const LlmUnavailable(500, 'key sekret and Bearer abc.def'),
        ),
      );
      final redacting = RedactingLlm(raw, secrets: const ['sekret']);

      await expectLater(
        _complete(redacting),
        throwsA(
          isA<LlmUnavailable>()
              .having((error) => error.status, 'status', 500)
              .having(
                (error) => error.message,
                'message',
                allOf(
                  contains('[redacted]'),
                  isNot(contains('sekret')),
                  isNot(contains('abc.def')),
                ),
              ),
        ),
      );
    });

    test('redacting leaves an unrelated message unchanged', () async {
      const error = LlmUnavailable(503, 'server unavailable');
      final raw = _ScriptedLlm((call) => Future<Turn>.error(error));
      final redacting = RedactingLlm(raw, secrets: const ['sekret']);

      await expectLater(_complete(redacting), throwsA(same(error)));
    });
  });
}

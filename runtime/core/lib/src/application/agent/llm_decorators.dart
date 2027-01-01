// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../../domain/messages.dart';
import '../../domain/ports/llm_port.dart';
import 'llm_redaction.dart';

/// An [LlmPort] that bounds each call with [timeout]
/// (docs/adr/0051-provider-decorator-chain.md).
///
/// The provider keeps its own transport timeout; this decorator enforces the
/// same configured value one layer higher, so a provider that ignores its
/// timeout cannot stall the run. A timed-out call is reported as
/// [LlmUnavailable] with a `null` status, the provider contract's shape for a
/// transport failure.
final class TimedLlm implements LlmPort {
  /// Wraps [inner] with [timeout].
  new(this._inner, this.timeout);

  final LlmPort _inner;

  /// The longest one call may take.
  final Duration timeout;

  static const String _timedOutMessage = 'model call timed out';

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    try {
      return await _inner
          .complete(
            messages: messages,
            tools: tools,
            maxOutputTokens: maxOutputTokens,
            outputSchema: outputSchema,
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const LlmUnavailable(null, _timedOutMessage);
    }
  }
}

/// An [LlmPort] that repeats a failed call up to `attempts` extra times
/// (docs/adr/0051-provider-decorator-chain.md).
///
/// Only a transient failure is retried: a timeout, an unavailable provider
/// with no status, `408`, `429`, or a status of `500` or above. A permanent
/// client error such as `400`, `401`, `403`, `404`, or the provider's malformed
/// body `LlmUnavailable(200)`, is rethrown at once. A malformed turn is a
/// returned [Turn] with [ToolCall.isMalformed] set, not an error, so it is
/// never retried; any other thrown error is rethrown at once. `attempts: 0`
/// makes exactly one call, `attempts: 2` at most three.
final class RetryingLlm implements LlmPort {
  /// Wraps [inner] with a retry budget of [attempts].
  new(this._inner, {required this.attempts}) : assert(attempts >= 0);

  final LlmPort _inner;

  /// The number of extra calls after the first.
  final int attempts;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    final maxCalls = attempts + 1;
    for (var call = 1; ; call++) {
      try {
        return await _inner.complete(
          messages: messages,
          tools: tools,
          maxOutputTokens: maxOutputTokens,
          outputSchema: outputSchema,
        );
      } catch (error) {
        if (call >= maxCalls || !_isRetryable(error)) rethrow;
      }
    }
  }

  /// Whether [error] is transient: a timeout or a retryable HTTP status.
  static bool _isRetryable(Object error) {
    if (error is TimeoutException) return true;
    if (error is! LlmUnavailable) return false;
    final status = error.status;
    return status == null || status == 408 || status == 429 || status >= 500;
  }
}

/// An [LlmPort] that removes configured secrets and bearer tokens from thrown
/// error messages (docs/adr/0051-provider-decorator-chain.md).
///
/// The exact configured secrets are supplied by the composition root from the
/// `models` block and are not pattern-derived; a bearer token is removed by a
/// fixed `Bearer` prefix match. It sits outermost so the error that leaves the
/// chain is already clean, and a message that contains neither a secret nor a
/// bearer token is rethrown unchanged. A failure that is neither
/// [LlmUnavailable] nor [StateError] is rethrown as a [StateError] carrying its
/// redacted description, with the original stack trace.
final class RedactingLlm implements LlmPort {
  /// Wraps [inner], redacting [secrets] and `Bearer <token>` fragments.
  new(this._inner, {required Iterable<String> secrets})
    : _redactor = LlmRedactor(secrets);

  final LlmPort _inner;

  final LlmRedactor _redactor;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
    Map<String, Object?>? outputSchema,
  }) async {
    try {
      return await _inner.complete(
        messages: messages,
        tools: tools,
        maxOutputTokens: maxOutputTokens,
        outputSchema: outputSchema,
      );
    } catch (error, stackTrace) {
      final redacted = _redactError(error);
      if (identical(redacted, error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      Error.throwWithStackTrace(redacted, stackTrace);
    }
  }

  Object _redactError(Object error) {
    if (error is LlmUnavailable) {
      final message = _redactor.redact(error.message);
      return message == error.message
          ? error
          : LlmUnavailable(error.status, message);
    }
    if (error is StateError) {
      final message = _redactor.redact(error.message);
      return message == error.message ? error : StateError(message);
    }
    final text = error.toString();
    final redacted = _redactor.redact(text);
    return redacted == text ? error : StateError(redacted);
  }
}

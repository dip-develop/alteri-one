// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../../domain/messages.dart';
import '../../domain/ports/llm_port.dart';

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

  /// The provider whose calls are bounded.
  final LlmPort _inner;

  /// The longest one call may take.
  final Duration timeout;

  /// The message of a timed-out call; it carries no prompt or response text.
  static const String _timedOutMessage = 'model call timed out';

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
  }) async {
    try {
      return await _inner
          .complete(
            messages: messages,
            tools: tools,
            maxOutputTokens: maxOutputTokens,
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
/// Only an unavailable provider or a timed-out call is retried. A malformed
/// reply is a returned [Turn] with [ToolCall.isMalformed] set, not an error,
/// so it is never retried; any other thrown error is rethrown at once.
/// `attempts: 0` makes exactly one call, `attempts: 2` at most three.
final class RetryingLlm implements LlmPort {
  /// Wraps [inner] with a retry budget of [attempts].
  new(this._inner, {required this.attempts}) : assert(attempts >= 0);

  /// The provider whose calls are retried.
  final LlmPort _inner;

  /// The number of extra calls after the first.
  final int attempts;

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
  }) async {
    final maxCalls = attempts + 1;
    for (var call = 1; ; call++) {
      try {
        return await _inner.complete(
          messages: messages,
          tools: tools,
          maxOutputTokens: maxOutputTokens,
        );
      } catch (error) {
        if (call >= maxCalls || !_isRetryable(error)) rethrow;
      }
    }
  }

  /// Whether [error] describes a provider that may succeed on a retry.
  static bool _isRetryable(Object error) =>
      error is LlmUnavailable || error is TimeoutException;
}

/// An [LlmPort] that removes configured secrets and bearer tokens from thrown
/// error messages (docs/adr/0051-provider-decorator-chain.md).
///
/// The secrets are supplied by the composition root from the `models` block;
/// the decorator never guesses them from a pattern. It sits outermost so the
/// error that leaves the chain is already clean, and a message that contains
/// neither a secret nor a bearer token is rethrown unchanged.
final class RedactingLlm implements LlmPort {
  /// Wraps [inner], redacting [secrets] and `Bearer <token>` fragments.
  new(this._inner, {required Iterable<String> secrets})
    : _secrets = [
        for (final secret in secrets)
          if (secret.isNotEmpty) secret,
      ]..sort((a, b) => b.length.compareTo(a.length));

  /// The provider whose errors are cleaned.
  final LlmPort _inner;

  /// The configured secrets, longest first so a longer secret wins.
  final List<String> _secrets;

  /// A bearer credential as it appears in a header or an echoed error.
  static final RegExp _bearer = RegExp(r'Bearer\s+\S+', caseSensitive: false);

  /// The replacement text.
  static const String _redacted = '[redacted]';

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
  }) async {
    try {
      return await _inner.complete(
        messages: messages,
        tools: tools,
        maxOutputTokens: maxOutputTokens,
      );
    } catch (error, stackTrace) {
      final redacted = _redactError(error);
      if (identical(redacted, error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      Error.throwWithStackTrace(redacted, stackTrace);
    }
  }

  /// [error] with every configured secret and bearer token replaced, or the
  /// same object when its message changes nothing.
  Object _redactError(Object error) {
    if (error is LlmUnavailable) {
      final message = _redactText(error.message);
      return message == error.message
          ? error
          : LlmUnavailable(error.status, message);
    }
    if (error is StateError) {
      final message = _redactText(error.message);
      return message == error.message ? error : StateError(message);
    }
    final text = error.toString();
    final redacted = _redactText(text);
    return redacted == text ? error : StateError(redacted);
  }

  /// [text] with every configured secret and bearer token replaced.
  String _redactText(String text) {
    var result = text;
    for (final secret in _secrets) {
      result = result.replaceAll(secret, _redacted);
    }
    return result.replaceAll(_bearer, 'Bearer $_redacted');
  }
}

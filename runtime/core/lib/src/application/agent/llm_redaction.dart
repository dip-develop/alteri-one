// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Removes the configured model secrets and bearer tokens from error text
/// (docs/adr/0051-provider-decorator-chain.md).
final class LlmRedactor {
  /// Creates a redactor for [secrets]; empty values are ignored.
  new([Iterable<String> secrets = const <String>[]])
    : _secrets = [
        for (final secret in secrets)
          if (secret.isNotEmpty) secret,
      ]..sort((a, b) => b.length.compareTo(a.length));

  final List<String> _secrets;

  static final RegExp _bearer = RegExp(r'Bearer\s+\S+', caseSensitive: false);

  static const String _replacement = '[redacted]';

  /// [text] with each configured secret, then a bearer token, replaced.
  String redact(String text) {
    var result = text;
    for (final secret in _secrets) {
      result = result.replaceAll(secret, _replacement);
    }
    return result.replaceAll(_bearer, 'Bearer $_replacement');
  }
}

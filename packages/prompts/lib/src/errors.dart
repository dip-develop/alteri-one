// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Thrown when a `.prompt` file is structurally invalid.
///
/// The message names the offending frontmatter key or template construct; it
/// never repeats an input value.
final class PromptFormatException implements Exception {
  /// Creates a format error with a human-readable [message].
  const new(this.message);

  /// What is wrong with the prompt file.
  final String message;

  @override
  String toString() => 'PromptFormatException: $message';
}

/// Thrown when prompt input does not satisfy the frontmatter schema.
///
/// Each entry in [errors] names the field path (for example `context[0].source`)
/// and the rule it broke; a rejected value is never echoed.
final class PromptValidationException implements Exception {
  /// Creates a validation error from the collected [errors].
  const new(this.errors);

  /// One message per violated rule.
  final List<String> errors;

  @override
  String toString() => 'PromptValidationException: ${errors.join('; ')}';
}

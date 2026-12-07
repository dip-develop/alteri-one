// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:dotprompt/dotprompt.dart';

import 'errors.dart';
import 'input_validator.dart';
import 'prompt_file.dart';

/// One rendered chat message: the role dotprompt emitted and its text.
final class RenderedMessage {
  /// Creates a rendered message.
  const new({required this.role, required this.text});

  /// The message role (`system`, `user`, `model` or `tool`).
  final String role;

  /// The rendered text of the message.
  final String text;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RenderedMessage && role == other.role && text == other.text;

  @override
  int get hashCode => Object.hash(role, text);

  @override
  String toString() => 'RenderedMessage(role: $role, text: $text)';
}

/// Renders a [PromptFile] with validated input.
///
/// Input is validated against the frontmatter schema before dotprompt sees it,
/// because dotprompt 2.0.1 has no strict mode and renders a missing variable as
/// an empty string (spike T8). Untrusted fragments arrive already wrapped by
/// the caller; the renderer places them verbatim and never builds a delimiter.
///
/// Rendering is text-only: media and other non-text parts are dropped.
final class PromptRenderer {
  /// Creates a renderer.
  const new([this._validator = const InputValidator()]);

  final InputValidator _validator;

  /// Renders [file] with [input].
  ///
  /// Throws [PromptValidationException] when the input violates the schema.
  Future<List<RenderedMessage>> render(
    PromptFile file,
    Map<String, Object?> input,
  ) async {
    final errors = _validator.validate(input: input, schema: file.inputSchema);
    if (errors.isNotEmpty) {
      throw PromptValidationException(errors);
    }

    final rendered = await Dotprompt().render(
      file.template,
      DataArgument(input: Map<String, dynamic>.from(input)),
    );
    return [
      for (final message in rendered.messages)
        RenderedMessage(role: message.role.value, text: _text(message)),
    ];
  }

  static String _text(Message message) {
    final buffer = StringBuffer();
    for (final part in message.content) {
      if (part is TextPart) buffer.write(part.text);
    }
    return buffer.toString();
  }
}

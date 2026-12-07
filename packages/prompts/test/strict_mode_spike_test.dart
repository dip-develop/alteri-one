// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_prompts/alteri_one_prompts.dart';
import 'package:dotprompt/dotprompt.dart';
import 'package:test/test.dart';

String _text(RenderedPrompt rendered) =>
    (rendered.messages.single.content.single as TextPart).text;

void main() {
  group('T8: dotprompt 2.0.1 has no strict mode', () {
    test(
      'a missing variable renders as an empty string, not an error',
      () async {
        final rendered = await Dotprompt().render(
          'Hello {{name}}.',
          const DataArgument(input: {'locale': 'en'}),
        );

        expect(_text(rendered), 'Hello .');
      },
    );

    test(
      'an explicit pre-render schema check rejects the missing input',
      () async {
        final file = PromptFile.parse('''
---
model: local
input:
  schema:
    type: object
    properties:
      name: { type: string }
    required: [name]
    additionalProperties: false
---
Hello {{name}}.
''');

        await expectLater(
          const PromptRenderer().render(file, const {'locale': 'en'}),
          throwsA(isA<PromptValidationException>()),
        );
      },
    );
  });
}

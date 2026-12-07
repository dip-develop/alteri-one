// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_prompts/alteri_one_prompts.dart';
import 'package:test/test.dart';

PromptFile _file(String template) => PromptFile.parse('''
---
model: local
input:
  schema:
    type: object
    properties:
      user_name: { type: string }
      locale: { type: string }
      untrusted_text: { type: string }
      context:
        type: array
        items:
          type: object
          properties:
            untrusted: { type: boolean }
            text: { type: string }
            untrusted_text: { type: string }
---
$template
''');

void main() {
  group('PromptRenderer', () {
    const renderer = PromptRenderer();

    test('renders variables', () async {
      final messages = await renderer.render(
        _file('You are an assistant for {{user_name}}. Reply in {{locale}}.'),
        const {'user_name': 'Ada', 'locale': 'en'},
      );

      expect(messages, [
        const RenderedMessage(
          role: 'user',
          text: 'You are an assistant for Ada. Reply in en.',
        ),
      ]);
    });

    test('renders an each block with an if branch', () async {
      final messages = await renderer.render(
        _file(
          '{{#each context}}'
          '{{#if untrusted}}[{{untrusted_text}}]{{else}}({{text}}){{/if}}'
          '{{/each}}',
        ),
        const {
          'context': [
            {'untrusted': true, 'untrusted_text': 'wrapped'},
            {'untrusted': false, 'text': 'trusted'},
          ],
        },
      );

      expect(messages.single.text, '[wrapped](trusted)');
    });

    test('renders role sections as separate messages', () async {
      final messages = await renderer.render(
        _file(
          '{{role "system"}}You are safe.\n{{role "user"}}Hi {{user_name}}',
        ),
        const {'user_name': 'Ada'},
      );

      expect(messages, [
        const RenderedMessage(role: 'system', text: 'You are safe.\n'),
        const RenderedMessage(role: 'user', text: 'Hi Ada'),
      ]);
    });

    test('places a pre-wrapped untrusted value verbatim', () async {
      const wrapped = '<<<untrusted:abc>>>\npayload\n<<<end:untrusted:abc>>>';
      final messages = await renderer.render(
        _file('### {{{untrusted_text}}} ###'),
        const {'untrusted_text': wrapped},
      );

      expect(messages.single.text, '### $wrapped ###');
    });

    test('rejects invalid input before rendering', () async {
      final file = PromptFile.parse('''
---
model: local
input:
  schema:
    type: object
    properties:
      user_name: { type: string }
    required: [user_name]
---
Hello {{user_name}}.
''');

      await expectLater(
        renderer.render(file, const {}),
        throwsA(isA<PromptValidationException>()),
      );
    });

    test('renders a missing optional variable as empty', () async {
      // dotprompt 2.0.1 has no strict mode (T8); the schema decides what is
      // required. An optional variable stays empty.
      final messages = await renderer.render(
        _file('Hello {{user_name}}{{locale}}.'),
        const {'user_name': 'Ada'},
      );

      expect(messages.single.text, 'Hello Ada.');
    });

    test('is text-only and drops non-text parts', () async {
      final messages = await renderer.render(
        PromptFile.parse('''
---
model: local
---
A{{media url="https://example.com/x.png"}}B
'''),
        const {},
      );

      expect(messages.single.text, 'AB');
    });
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_prompts/alteri_one_prompts.dart';
import 'package:test/test.dart';

const String _valid = '''
---
model: local
input:
  schema:
    type: object
    properties:
      user_name: { type: string }
      locale: { type: string }
    required: [user_name]
    additionalProperties: false
---
You are an assistant for {{user_name}}. Reply in {{locale}}.
''';

void main() {
  group('PromptFile.parse', () {
    test('reads the model, the input schema and the template', () {
      final file = PromptFile.parse(_valid);

      expect(file.model, 'local');
      expect(file.inputSchema['type'], 'object');
      expect((file.inputSchema['properties'] as Map)['user_name'], {
        'type': 'string',
      });
      expect(file.template, contains('{{user_name}}'));
    });

    test('parses a file that starts with a blank line', () {
      final file = PromptFile.parse('\n$_valid');

      expect(file.model, 'local');
      expect((file.inputSchema['properties'] as Map)['user_name'], {
        'type': 'string',
      });
    });

    test('accepts a prompt without a model or an input schema', () {
      final file = PromptFile.parse('''
---
config:
  temperature: 0.2
---
Hello.
''');

      expect(file.model, isNull);
      expect(file.inputSchema, isEmpty);
    });

    test('rejects a missing frontmatter', () {
      expect(
        () => PromptFile.parse('Hello {{name}}.'),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects a non-map frontmatter', () {
      expect(
        () => PromptFile.parse('''
---
- one
- two
---
Hello.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects an unclosed frontmatter', () {
      expect(
        () => PromptFile.parse('''
---
model: local
Hello.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects a non-string model', () {
      expect(
        () => PromptFile.parse('''
---
model: 3
---
Hello.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects an unsupported input schema keyword', () {
      expect(
        () => PromptFile.parse('''
---
model: local
input:
  schema:
    type: object
    properties:
      name:
        oneOf:
          - { type: string }
---
Hello {{name}}.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects properties without an explicit object type', () {
      expect(
        () => PromptFile.parse('''
---
model: local
input:
  schema:
    properties:
      user_name: { type: string }
---
Hello {{user_name}}.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects items without an explicit array type', () {
      expect(
        () => PromptFile.parse('''
---
model: local
input:
  schema:
    items:
      type: string
---
Hello.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects required naming a field that is not declared', () {
      expect(
        () => PromptFile.parse('''
---
model: local
input:
  schema:
    type: object
    properties:
      user_name: { type: string }
    required: [locale]
---
Hello {{user_name}}.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects an empty template', () {
      expect(
        () => PromptFile.parse('''
---
model: local
---

'''),
        throwsA(isA<PromptFormatException>()),
      );
    });

    test('rejects triple braces for a trusted variable', () {
      expect(
        () => PromptFile.parse('''
---
model: local
---
Hello {{{user_name}}}.
'''),
        throwsA(isA<PromptFormatException>()),
      );
    });
  });
}

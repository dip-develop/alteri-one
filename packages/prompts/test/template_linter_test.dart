// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_prompts/alteri_one_prompts.dart';
import 'package:test/test.dart';

void main() {
  group('TemplateLinter', () {
    const linter = TemplateLinter();

    test('accepts triple braces for an untrusted_ variable', () {
      expect(linter.lint('{{{untrusted_text}}}'), isEmpty);
    });

    test('accepts escaped braces for a trusted variable', () {
      expect(linter.lint('{{user_name}}'), isEmpty);
    });

    test('rejects triple braces for a trusted variable', () {
      final violations = linter.lint('Hello {{{user_name}}}.');

      expect(violations, hasLength(1));
      expect(violations.single, contains('untrusted_'));
    });

    test('rejects a raw trusted value inside an each block', () {
      final violations = linter.lint('{{#each context}}{{{text}}}{{/each}}');

      expect(violations, hasLength(1));
      expect(violations.single, contains('inside {{#each}}'));
    });

    test('accepts an each block that renders an untrusted_ value raw', () {
      expect(
        linter.lint(
          '{{#each context}}'
          '{{#if untrusted}}{{{untrusted_text}}}{{else}}{{text}}{{/if}}'
          '{{/each}}',
        ),
        isEmpty,
      );
    });

    test('check throws PromptFormatException', () {
      expect(
        () => linter.check('{{{user_name}}}'),
        throwsA(isA<PromptFormatException>()),
      );
    });
  });
}

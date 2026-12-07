// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_prompts/alteri_one_prompts.dart';
import 'package:test/test.dart';

const Map<String, Object?> _schema = {
  'type': 'object',
  'properties': {
    'user_name': {'type': 'string'},
    'locale': {
      'type': 'string',
      'enum': ['en', 'de'],
    },
    'context': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'source': {'type': 'string'},
          'untrusted': {'type': 'boolean'},
          'untrusted_text': {'type': 'string'},
        },
        'required': ['source'],
        'additionalProperties': false,
      },
    },
  },
  'required': ['user_name'],
  'additionalProperties': false,
};

void main() {
  group('InputValidator', () {
    const validator = InputValidator();

    test('accepts valid nested input', () {
      final errors = validator.validate(
        input: const {
          'user_name': 'Ada',
          'locale': 'en',
          'context': [
            {'source': 'web', 'untrusted': true, 'untrusted_text': 'x'},
          ],
        },
        schema: _schema,
      );

      expect(errors, isEmpty);
    });

    test('rejects a missing required field', () {
      final errors = validator.validate(input: const {}, schema: _schema);

      expect(errors, contains("field 'user_name' is required"));
    });

    test('rejects a wrong type and names the field', () {
      final errors = validator.validate(
        input: const {'user_name': 42},
        schema: _schema,
      );

      expect(errors, contains("field 'user_name' must be of type string"));
    });

    test('rejects an unknown field when additionalProperties is false', () {
      final errors = validator.validate(
        input: const {'user_name': 'Ada', 'extra': true},
        schema: _schema,
      );

      expect(errors, contains("field 'extra' is not allowed"));
    });

    test('rejects a value outside the enum', () {
      final errors = validator.validate(
        input: const {'user_name': 'Ada', 'locale': 'fr'},
        schema: _schema,
      );

      expect(
        errors,
        contains("field 'locale' is not one of the allowed values"),
      );
    });

    test('names a nested array item path', () {
      final errors = validator.validate(
        input: const {
          'user_name': 'Ada',
          'context': [
            {'untrusted': false},
          ],
        },
        schema: _schema,
      );

      expect(errors, contains("field 'context[0].source' is required"));
    });

    test('ignores non-string required entries instead of throwing', () {
      final errors = validator.validate(
        input: const {},
        schema: const {
          'type': 'object',
          'properties': {
            'user_name': {'type': 'string'},
          },
          'required': ['user_name', 42],
        },
      );

      expect(errors, contains("field 'user_name' is required"));
    });

    test('never echoes the rejected value', () {
      final errors = validator.validate(
        input: const {'user_name': 'super-secret-token'},
        schema: const {
          'type': 'object',
          'properties': {
            'user_name': {'type': 'integer'},
          },
        },
      );

      expect(errors, isNotEmpty);
      expect(errors.join(' '), isNot(contains('super-secret-token')));
    });
  });
}

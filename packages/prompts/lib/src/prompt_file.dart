// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:dotprompt/dotprompt.dart';

import 'errors.dart';
import 'template_linter.dart';

/// A parsed `.prompt` file: frontmatter metadata plus the Handlebars template.
///
/// Only the JSON Schema subset listed on [inputSchema] is accepted; anything
/// outside it is rejected at parse time rather than silently ignored at
/// render time.
final class PromptFile {
  const new _({
    required this.model,
    required this.inputSchema,
    required this.template,
  });

  /// Parses [source] and enforces the section 13 format rules.
  ///
  /// Throws [PromptFormatException] for a missing or non-map frontmatter, an
  /// unsupported input schema, an empty template, or a linter violation.
  factory parse(String source) {
    final normalized = source.trimLeft();
    if (!normalized.startsWith('---')) {
      throw const PromptFormatException(
        'missing frontmatter: a .prompt file must start with ---',
      );
    }

    final Prompt parsed;
    try {
      parsed = Parser.parse(normalized);
    } on ParseException catch (error) {
      throw PromptFormatException('invalid frontmatter: ${error.message}');
    } on Object {
      throw const PromptFormatException('invalid frontmatter');
    }

    final modelValue = parsed.config['model'];
    if (modelValue != null && modelValue is! String) {
      throw const PromptFormatException("frontmatter 'model' must be a string");
    }
    final model = modelValue as String?;
    if (model != null && model.trim().isEmpty) {
      throw const PromptFormatException(
        "frontmatter 'model' must not be empty",
      );
    }

    final inputSchema = _readInputSchema(parsed.config);
    if (parsed.template.trim().isEmpty) {
      throw const PromptFormatException(
        'missing template: the body after the frontmatter is empty',
      );
    }
    const TemplateLinter().check(parsed.template);

    return PromptFile._(
      model: model,
      inputSchema: inputSchema,
      template: parsed.template,
    );
  }

  /// The model named in the frontmatter, or `null` when it is absent.
  final String? model;

  /// The input schema, a supported subset of JSON Schema.
  ///
  /// Supported keywords: `type` (`object`, `array`, `string`, `number`,
  /// `integer`, `boolean`, `null`), `properties`, `required`, `enum` of
  /// primitive values, `items`, `additionalProperties` (boolean), and the
  /// `description` and `title` annotations.
  final Map<String, Object?> inputSchema;

  /// The Handlebars template body.
  final String template;

  static Map<String, Object?> _readInputSchema(Map<String, dynamic> config) {
    final input = config['input'];
    if (input == null) return const <String, Object?>{};
    if (input is! Map) {
      throw const PromptFormatException(
        "frontmatter 'input' must be a map with a 'schema' member",
      );
    }

    final schemaValue = input['schema'];
    if (schemaValue == null) return const <String, Object?>{};
    if (schemaValue is! Map) {
      throw const PromptFormatException(
        "frontmatter 'input.schema' must be a JSON Schema object",
      );
    }

    final schema = schemaValue.map<String, Object?>(
      (key, value) => MapEntry(key.toString(), value),
    );
    _checkSchema(schema, 'input.schema');
    return schema;
  }

  static const Set<String> _supportedKeywords = {
    'type',
    'properties',
    'required',
    'enum',
    'items',
    'additionalProperties',
    'description',
    'title',
  };

  static const Set<String> _supportedTypes = {
    'object',
    'array',
    'string',
    'number',
    'integer',
    'boolean',
    'null',
  };

  static void _checkSchema(Map<String, Object?> schema, String path) {
    for (final keyword in schema.keys) {
      if (!_supportedKeywords.contains(keyword)) {
        throw PromptFormatException(
          "$path uses unsupported JSON Schema keyword '$keyword'; supported "
          'keywords are ${_supportedKeywords.join(', ')}',
        );
      }
    }

    final type = schema['type'];
    if (type != null && (type is! String || !_supportedTypes.contains(type))) {
      throw PromptFormatException(
        "$path.type must be one of ${_supportedTypes.join(', ')}",
      );
    }

    final properties = schema['properties'];
    if (properties != null) {
      if (type != 'object') {
        throw PromptFormatException("$path.properties requires type 'object'");
      }
      if (properties is! Map) {
        throw PromptFormatException('$path.properties must be a map');
      }
      for (final entry in properties.entries) {
        final name = entry.key.toString();
        final child = entry.value;
        if (child is! Map) {
          throw PromptFormatException(
            '$path.properties.$name must be a schema map',
          );
        }
        _checkSchema(child.cast<String, Object?>(), '$path.properties.$name');
      }
    }

    final required = schema['required'];
    if (required != null) {
      if (type != 'object') {
        throw PromptFormatException("$path.required requires type 'object'");
      }
      if (required is! List) {
        throw PromptFormatException('$path.required must be a list');
      }
      final declared =
          (properties as Map?)?.keys.map((key) => key.toString()).toSet() ??
          const <String>{};
      for (final item in required) {
        if (item is! String) {
          throw PromptFormatException(
            '$path.required must contain only field names',
          );
        }
        if (!declared.contains(item)) {
          throw PromptFormatException(
            "$path.required names '$item', which is not in properties",
          );
        }
      }
    }

    final additional = schema['additionalProperties'];
    if (additional != null && additional is! bool) {
      throw PromptFormatException(
        '$path.additionalProperties must be a boolean',
      );
    }

    final items = schema['items'];
    if (items != null) {
      if (type != 'array') {
        throw PromptFormatException("$path.items requires type 'array'");
      }
      if (items is! Map) {
        throw PromptFormatException('$path.items must be a schema map');
      }
      _checkSchema(items.cast<String, Object?>(), '$path.items');
    }

    final values = schema['enum'];
    if (values != null) {
      if (values is! List || values.isEmpty) {
        throw PromptFormatException('$path.enum must be a non-empty list');
      }
      for (final value in values) {
        if (value is Map || value is List) {
          throw PromptFormatException('$path.enum values must be primitives');
        }
      }
    }

    for (final annotation in const ['description', 'title']) {
      final value = schema[annotation];
      if (value != null && value is! String) {
        throw PromptFormatException('$path.$annotation must be a string');
      }
    }
  }
}

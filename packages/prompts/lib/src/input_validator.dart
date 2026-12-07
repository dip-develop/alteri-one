// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Validates prompt input against the JSON Schema subset used in `.prompt`
/// frontmatter.
///
/// dotprompt 2.0.1 has no strict mode: a variable that is missing from the
/// input renders as an empty string instead of failing (spike T8). The
/// renderer therefore runs this check before every render. The supported
/// subset is `type` (`object`, `array`, `string`, `number`, `integer`,
/// `boolean`, `null`), `properties`, `required`, `enum` (primitive values),
/// `items`, `additionalProperties` (boolean) and the `description`/`title`
/// annotations.
final class InputValidator {
  /// Creates a validator.
  const new();

  /// Returns one message per violated rule, empty when [input] is valid.
  ///
  /// Each message names the field path; no input value is included in it.
  List<String> validate({
    required Map<String, Object?> input,
    required Map<String, Object?> schema,
  }) {
    final errors = <String>[];
    _validateValue(input, schema, '', errors);
    return errors;
  }

  void _validateValue(
    Object? value,
    Map<String, Object?> schema,
    String path,
    List<String> errors,
  ) {
    final type = schema['type'];
    if (type is String && !_matchesType(value, type)) {
      errors.add('${_field(path)} must be of type $type');
      return;
    }

    final enumValues = schema['enum'];
    if (enumValues is List && !enumValues.contains(value)) {
      errors.add('${_field(path)} is not one of the allowed values');
    }

    final properties = schema['properties'];
    if (type == 'object' || properties is Map) {
      if (value is! Map) {
        errors.add('${_field(path)} must be an object');
        return;
      }
      _validateObject(value, schema, path, errors);
      return;
    }

    if (type == 'array') {
      if (value is! List) {
        errors.add('${_field(path)} must be an array');
        return;
      }
      final items = schema['items'];
      if (items is Map) {
        final itemSchema = items.cast<String, Object?>();
        for (var index = 0; index < value.length; index++) {
          _validateValue(value[index], itemSchema, '$path[$index]', errors);
        }
      }
    }
  }

  void _validateObject(
    Map<dynamic, dynamic> value,
    Map<String, Object?> schema,
    String path,
    List<String> errors,
  ) {
    final rawProperties = schema['properties'];
    final properties = rawProperties is Map
        ? rawProperties.map<String, Object?>(
            (key, value) => MapEntry(key.toString(), value),
          )
        : const <String, Object?>{};
    final rawRequired = schema['required'];
    final required = rawRequired is List
        ? rawRequired.whereType<String>()
        : const <String>[];

    for (final name in required) {
      if (!value.containsKey(name)) {
        errors.add('${_field(path, name)} is required');
      }
    }

    final allowAdditional = schema['additionalProperties'] != false;
    for (final entry in value.entries) {
      final name = entry.key.toString();
      final childPath = path.isEmpty ? name : '$path.$name';
      final childSchema = properties[name];
      if (childSchema is Map) {
        _validateValue(
          entry.value,
          childSchema.cast<String, Object?>(),
          childPath,
          errors,
        );
      } else if (!allowAdditional) {
        errors.add('${_field(childPath)} is not allowed');
      }
    }
  }

  static bool _matchesType(Object? value, String type) => switch (type) {
    'string' => value is String,
    'number' => value is num,
    'integer' => value is int,
    'boolean' => value is bool,
    'array' => value is List,
    'object' => value is Map,
    'null' => value == null,
    _ => false,
  };

  static String _field(String path, [String? name]) {
    if (path.isEmpty) return name == null ? 'input' : "field '$name'";
    if (name == null) return "field '$path'";
    return "field '$path.$name'";
  }
}

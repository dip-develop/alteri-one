// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:yaml/yaml.dart';

const Set<String> _topLevelKeys = <String>{
  'colors',
  'spacing',
  'radii',
  'typography',
};

const Set<String> _requiredColorRoles = <String>{
  'background',
  'surface',
  'surfaceAlt',
  'textPrimary',
  'textSecondary',
  'accent',
  'danger',
  'success',
  'warning',
  'border',
};

const Set<String> _requiredSpacingSteps = <String>{
  'xs',
  'sm',
  'md',
  'lg',
  'xl',
};
const Set<String> _requiredRadii = <String>{'sm', 'md', 'lg'};
const Set<String> _requiredFontSizes = <String>{
  'caption',
  'body',
  'title',
  'heading',
};
const Set<String> _requiredFontWeights = <String>{'regular', 'medium', 'bold'};

final RegExp _identifierPattern = RegExp(r'^[a-z][A-Za-z0-9]*$');
final RegExp _colorPattern = RegExp(r'^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');

/// A validated set of design tokens read from `tokens.yaml`.
///
/// `TokenSpec.parse` validates the document and `renderTokensSource` turns the
/// result into the generated `AlteriOneTokens` theme extension.
final class TokenSpec {
  /// Creates a token specification from already-validated values.
  new({
    required this.colors,
    required this.spacing,
    required this.radii,
    required this.fontSizes,
    required this.fontWeights,
  });

  /// Parses and validates a `tokens.yaml` document.
  ///
  /// Throws a [FormatException] that names [origin] when a required section,
  /// role, or value is missing or malformed.
  factory parse(String source, {String origin = 'tokens.yaml'}) {
    final Object? document;
    try {
      document = loadYaml(source);
    } on YamlException catch (error) {
      throw FormatException('$origin: invalid YAML: ${error.message}');
    }
    if (document is! YamlMap) {
      throw FormatException('$origin: the document must be a mapping');
    }
    _rejectUnknownKeys(document, _topLevelKeys, 'the document', origin);

    final YamlMap typography = _section(document, 'typography', origin);
    _rejectUnknownKeys(
      typography,
      const <String>{'sizes', 'weights'},
      'typography',
      origin,
    );

    final TokenSpec spec = TokenSpec(
      colors: _parseColors(_section(document, 'colors', origin), origin),
      spacing: _parseNumbers(
        _section(document, 'spacing', origin),
        'spacing',
        origin,
        requiredKeys: _requiredSpacingSteps,
      ),
      radii: _parseNumbers(
        _section(document, 'radii', origin),
        'radii',
        origin,
        requiredKeys: _requiredRadii,
      ),
      fontSizes: _parseNumbers(
        _section(typography, 'sizes', origin),
        'typography.sizes',
        origin,
        requiredKeys: _requiredFontSizes,
        positive: true,
      ),
      fontWeights: _parseWeights(
        _section(typography, 'weights', origin),
        origin,
      ),
    );
    spec._checkFieldNames(origin);
    return spec;
  }

  /// Colour roles as `0xAARRGGBB` values.
  final Map<String, int> colors;

  /// Spacing steps in logical pixels.
  final Map<String, double> spacing;

  /// Corner radii in logical pixels.
  final Map<String, double> radii;

  /// Font sizes in logical pixels.
  final Map<String, double> fontSizes;

  /// Font weights as hundreds, from 100 to 900.
  final Map<String, int> fontWeights;

  void _checkFieldNames(String origin) {
    final Set<String> seen = <String>{};
    for (final String name in <String>[
      ...colors.keys,
      ..._prefixed(spacing, 'spacing'),
      ..._prefixed(radii, 'radius'),
      ..._prefixed(fontSizes, 'fontSize'),
      ..._prefixed(fontWeights, 'fontWeight'),
    ]) {
      if (!seen.add(name)) {
        throw FormatException(
          '$origin: token "$name" is generated twice; rename one of the keys',
        );
      }
    }
  }
}

Iterable<String> _prefixed(Map<String, Object> values, String prefix) =>
    values.keys.map((String key) => '$prefix${_capitalize(key)}');

YamlMap _section(YamlMap document, String key, String origin) {
  final Object? value = document[key];
  if (value is! YamlMap) {
    throw FormatException('$origin: "$key" must be a mapping');
  }
  return value;
}

void _rejectUnknownKeys(
  YamlMap map,
  Set<String> allowed,
  String section,
  String origin,
) {
  for (final Object? key in map.keys) {
    if (key is! String || !allowed.contains(key)) {
      throw FormatException(
        '$origin: unknown key "$key" in $section; allowed: '
        '${allowed.join(', ')}',
      );
    }
  }
}

Map<String, int> _parseColors(YamlMap section, String origin) {
  _requireKeys(section, _requiredColorRoles, 'colors', origin);
  final Map<String, int> colors = <String, int>{};
  for (final MapEntry<Object?, Object?> entry in section.entries) {
    final String key = _identifier(entry.key, 'colors', origin);
    colors[key] = _color(entry.value, 'colors.$key', origin);
  }
  return Map<String, int>.unmodifiable(colors);
}

Map<String, double> _parseNumbers(
  YamlMap section,
  String sectionName,
  String origin, {
  required Set<String> requiredKeys,
  bool positive = false,
}) {
  _requireKeys(section, requiredKeys, sectionName, origin);
  final Map<String, double> numbers = <String, double>{};
  for (final MapEntry<Object?, Object?> entry in section.entries) {
    final String key = _identifier(entry.key, sectionName, origin);
    final Object? value = entry.value;
    if (value is! num || !value.toDouble().isFinite) {
      throw FormatException('$origin: $sectionName.$key must be a number');
    }
    final double number = value.toDouble();
    if (positive ? number <= 0 : number < 0) {
      throw FormatException(
        '$origin: $sectionName.$key must be '
        '${positive ? 'positive' : 'non-negative'}',
      );
    }
    numbers[key] = number;
  }
  return Map<String, double>.unmodifiable(numbers);
}

Map<String, int> _parseWeights(YamlMap section, String origin) {
  _requireKeys(section, _requiredFontWeights, 'typography.weights', origin);
  final Map<String, int> weights = <String, int>{};
  for (final MapEntry<Object?, Object?> entry in section.entries) {
    final String key = _identifier(entry.key, 'typography.weights', origin);
    final Object? value = entry.value;
    if (value is! int || value < 100 || value > 900 || value % 100 != 0) {
      throw FormatException(
        '$origin: typography.weights.$key must be a multiple of 100 '
        'between 100 and 900',
      );
    }
    weights[key] = value;
  }
  return Map<String, int>.unmodifiable(weights);
}

void _requireKeys(
  YamlMap section,
  Set<String> required,
  String sectionName,
  String origin,
) {
  for (final String key in required) {
    if (!section.containsKey(key)) {
      throw FormatException('$origin: missing required key $sectionName.$key');
    }
  }
}

String _identifier(Object? key, String section, String origin) {
  if (key is! String || !_identifierPattern.hasMatch(key)) {
    throw FormatException(
      '$origin: $section key "$key" must be lowerCamelCase',
    );
  }
  return key;
}

int _color(Object? value, String path, String origin) {
  if (value is! String || !_colorPattern.hasMatch(value)) {
    throw FormatException(
      '$origin: $path must be a "#RRGGBB" or "#AARRGGBB" colour',
    );
  }
  final String hex = value.substring(1);
  final int digits = int.parse(hex, radix: 16);
  return hex.length == 6 ? 0xFF000000 | digits : digits;
}

/// Renders the Dart source of the `AlteriOneTokens` theme extension.
///
/// The output is deterministic for a given [spec] and is already formatted; the
/// builder writes it verbatim so `codegen_check` stays stable.
String renderTokensSource(TokenSpec spec) {
  final StringBuffer out = StringBuffer()
    ..writeln('// Copyright 2026 The AlteriOne Authors.')
    ..writeln('// SPDX-License-Identifier: Apache-2.0')
    ..writeln('//')
    ..writeln('// GENERATED CODE - DO NOT MODIFY BY HAND')
    ..writeln('// Generated by the alteri_one_design builder from tokens.yaml.')
    ..writeln('// ignore_for_file: prefer_const_constructors')
    ..writeln()
    ..writeln("import 'package:material_ui/material_ui.dart';")
    ..writeln()
    ..writeln('/// The AlteriOne design tokens, generated from `tokens.yaml`.')
    ..writeln('///')
    ..writeln(
      '/// Read the active tokens from '
      '`Theme.of(context).extension<AlteriOneTokens>()`.',
    )
    ..writeln(
      'final class AlteriOneTokens extends ThemeExtension<AlteriOneTokens> {',
    )
    ..writeln('  /// Creates a token set.')
    ..writeln('  const new({');
  for (final String field in _allFields(spec)) {
    out.writeln('    required this.$field,');
  }
  out
    ..writeln('  });')
    ..writeln()
    ..writeln('  /// The default dark palette.')
    ..writeln('  static const AlteriOneTokens dark = AlteriOneTokens(');
  for (final MapEntry<String, String> entry in _darkValues(spec).entries) {
    out.writeln('    ${entry.key}: ${entry.value},');
  }
  out.writeln('  );');

  for (final MapEntry<String, String> entry in _fieldsWithTypes(spec).entries) {
    out
      ..writeln()
      ..writeln('  /// ${_fieldDoc(entry.key)}')
      ..writeln('  final ${entry.value} ${entry.key};');
  }

  out
    ..writeln()
    ..writeln('  @override')
    ..writeln('  AlteriOneTokens copyWith({');
  for (final MapEntry<String, String> entry in _fieldsWithTypes(spec).entries) {
    out.writeln('    ${entry.value}? ${entry.key},');
  }
  out
    ..writeln('  }) {')
    ..writeln('    return AlteriOneTokens(');
  for (final String field in _allFields(spec)) {
    out.writeln('      $field: $field ?? this.$field,');
  }
  out
    ..writeln('    );')
    ..writeln('  }')
    ..writeln()
    ..writeln('  @override')
    ..writeln(
      '  AlteriOneTokens lerp(covariant AlteriOneTokens? other, double t) {',
    )
    ..writeln('    if (other == null) return this;')
    ..writeln('    t = t.clamp(0.0, 1.0).toDouble();')
    ..writeln('    return AlteriOneTokens(');
  for (final MapEntry<String, String> entry in _inlineLerpExpressions(
    spec,
  ).entries) {
    out.writeln('      ${entry.key}: ${entry.value},');
  }
  for (final String field in _prefixed(spec.fontWeights, 'fontWeight')) {
    final String inline =
        '      $field: _lerpFontWeight($field, other.$field, t),';
    if (inline.length <= 80) {
      out.writeln(inline);
      continue;
    }
    out
      ..writeln('      $field: _lerpFontWeight(')
      ..writeln('        $field,')
      ..writeln('        other.$field,')
      ..writeln('        t,')
      ..writeln('      ),');
  }
  out
    ..writeln('    );')
    ..writeln('  }')
    ..writeln()
    ..writeln('  @override')
    ..writeln('  bool operator ==(Object other) {')
    ..writeln('    if (other is! AlteriOneTokens) return false;');
  final List<String> fields = _allFields(spec);
  for (int index = 0; index < fields.length; index++) {
    final String prefix = index == 0 ? '    return ' : '        ';
    final String suffix = index == fields.length - 1 ? ';' : ' &&';
    final String field = fields[index];
    out.writeln('$prefix$field == other.$field$suffix');
  }
  out
    ..writeln('  }')
    ..writeln()
    ..writeln('  @override')
    ..writeln('  int get hashCode => Object.hashAll(<Object?>[');
  for (final String field in fields) {
    out.writeln('    $field,');
  }
  out
    ..writeln('  ]);')
    ..writeln('}')
    ..writeln()
    ..writeln(
      'double _lerpDouble(double a, double b, double t) => a + (b - a) * t;',
    )
    ..writeln()
    ..writeln(
      'FontWeight _lerpFontWeight(FontWeight a, FontWeight b, double t) {',
    )
    ..writeln('  return FontWeight.lerp(a, b, t) ?? a;')
    ..writeln('}');
  return out.toString();
}

List<String> _allFields(TokenSpec spec) => <String>[
  ...spec.colors.keys,
  ..._prefixed(spec.spacing, 'spacing'),
  ..._prefixed(spec.radii, 'radius'),
  ..._prefixed(spec.fontSizes, 'fontSize'),
  ..._prefixed(spec.fontWeights, 'fontWeight'),
];

Map<String, String> _fieldsWithTypes(TokenSpec spec) => <String, String>{
  for (final String key in spec.colors.keys) key: 'Color',
  for (final MapEntry<String, double> entry in spec.spacing.entries)
    'spacing${_capitalize(entry.key)}': 'double',
  for (final MapEntry<String, double> entry in spec.radii.entries)
    'radius${_capitalize(entry.key)}': 'double',
  for (final MapEntry<String, double> entry in spec.fontSizes.entries)
    'fontSize${_capitalize(entry.key)}': 'double',
  for (final MapEntry<String, int> entry in spec.fontWeights.entries)
    'fontWeight${_capitalize(entry.key)}': 'FontWeight',
};

Map<String, String> _darkValues(TokenSpec spec) => <String, String>{
  for (final MapEntry<String, int> entry in spec.colors.entries)
    entry.key: 'Color(${_hexLiteral(entry.value)})',
  for (final MapEntry<String, double> entry in spec.spacing.entries)
    'spacing${_capitalize(entry.key)}': _doubleLiteral(entry.value),
  for (final MapEntry<String, double> entry in spec.radii.entries)
    'radius${_capitalize(entry.key)}': _doubleLiteral(entry.value),
  for (final MapEntry<String, double> entry in spec.fontSizes.entries)
    'fontSize${_capitalize(entry.key)}': _doubleLiteral(entry.value),
  for (final MapEntry<String, int> entry in spec.fontWeights.entries)
    'fontWeight${_capitalize(entry.key)}': 'FontWeight.w${entry.value}',
};

Map<String, String> _inlineLerpExpressions(TokenSpec spec) => <String, String>{
  for (final String key in spec.colors.keys)
    key: 'Color.lerp($key, other.$key, t)!',
  for (final String key in <String>[
    ..._prefixed(spec.spacing, 'spacing'),
    ..._prefixed(spec.radii, 'radius'),
    ..._prefixed(spec.fontSizes, 'fontSize'),
  ])
    key: '_lerpDouble($key, other.$key, t)',
};

String _capitalize(String value) =>
    '${value.substring(0, 1).toUpperCase()}${value.substring(1)}';

String _fieldDoc(String field) {
  if (field.startsWith('spacing')) {
    return 'The `${_lowerFirst(field.substring(7))}` spacing step, '
        'in logical pixels.';
  }
  if (field.startsWith('radius')) {
    return 'The `${_lowerFirst(field.substring(6))}` corner radius, '
        'in logical pixels.';
  }
  if (field.startsWith('fontSize')) {
    return 'The `${_lowerFirst(field.substring(8))}` font size, '
        'in logical pixels.';
  }
  if (field.startsWith('fontWeight')) {
    return 'The `${_lowerFirst(field.substring(10))}` font weight.';
  }
  return 'The `$field` colour role.';
}

String _lowerFirst(String value) =>
    '${value.substring(0, 1).toLowerCase()}${value.substring(1)}';

String _hexLiteral(int argb) =>
    '0x${argb.toRadixString(16).toUpperCase().padLeft(8, '0')}';

String _doubleLiteral(double value) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(1);
  return value.toString();
}

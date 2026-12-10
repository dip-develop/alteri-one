// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_design/alteri_one_design.dart';
import 'package:alteri_one_design/src/tokens_codegen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final String yamlSource = File('tokens.yaml').readAsStringSync();
  final TokenSpec spec = TokenSpec.parse(yamlSource);
  final String generated = File('lib/src/tokens.g.dart').readAsStringSync();

  test('the generated tokens carry every colour role from tokens.yaml', () {
    final Set<String> declared = RegExp(r'final Color (\w+);')
        .allMatches(generated)
        .map((RegExpMatch match) => match.group(1)!)
        .toSet();
    expect(declared, spec.colors.keys.toSet());

    for (final MapEntry<String, int> entry in spec.colors.entries) {
      expect(
        generated,
        contains('    ${entry.key}: Color(${_argbLiteral(entry.value)}),'),
        reason: '${entry.key} must keep the value from tokens.yaml',
      );
    }
  });

  test('the generated tokens carry every spacing, radius, and type step', () {
    final Set<String> doubles = RegExp(r'final double (\w+);')
        .allMatches(generated)
        .map((RegExpMatch match) => match.group(1)!)
        .toSet();
    expect(doubles, <String>{
      for (final String key in spec.spacing.keys) 'spacing${_cap(key)}',
      for (final String key in spec.radii.keys) 'radius${_cap(key)}',
      for (final String key in spec.fontSizes.keys) 'fontSize${_cap(key)}',
    });

    final Set<String> weights = RegExp(r'final FontWeight (\w+);')
        .allMatches(generated)
        .map((RegExpMatch match) => match.group(1)!)
        .toSet();
    expect(weights, <String>{
      for (final String key in spec.fontWeights.keys) 'fontWeight${_cap(key)}',
    });

    for (final MapEntry<String, double> entry in spec.spacing.entries) {
      expect(
        generated,
        contains(
          '    spacing${_cap(entry.key)}: ${_doubleLiteral(entry.value)},',
        ),
      );
    }
    for (final MapEntry<String, double> entry in spec.radii.entries) {
      expect(
        generated,
        contains(
          '    radius${_cap(entry.key)}: ${_doubleLiteral(entry.value)},',
        ),
      );
    }
    for (final MapEntry<String, double> entry in spec.fontSizes.entries) {
      expect(
        generated,
        contains(
          '    fontSize${_cap(entry.key)}: ${_doubleLiteral(entry.value)},',
        ),
      );
    }
    for (final MapEntry<String, int> entry in spec.fontWeights.entries) {
      expect(
        generated,
        contains(
          '    fontWeight${_cap(entry.key)}: FontWeight.w${entry.value},',
        ),
      );
    }
  });

  test('the default instance reflects the parsed tokens', () {
    const AlteriOneTokens tokens = AlteriOneTokens.dark;
    expect(tokens.background, isA<Color>());
    expect(tokens.spacingMd, spec.spacing['md']);
    expect(tokens.radiusLg, spec.radii['lg']);
    expect(tokens.fontSizeBody, spec.fontSizes['body']);
    expect(tokens.fontWeightBold, FontWeight.w700);
    expect(tokens, isA<ThemeExtension<AlteriOneTokens>>());
  });

  test('a missing required key fails parsing', () {
    final String withoutBorder = yamlSource.replaceFirst(
      RegExp(r'\n  border: "[^"]+"'),
      '',
    );
    expect(withoutBorder, isNot(yamlSource));
    expect(
      () => TokenSpec.parse(withoutBorder),
      throwsA(
        isA<FormatException>().having(
          (FormatException error) => error.message,
          'message',
          contains('colors.border'),
        ),
      ),
    );
  });

  test('an unknown key or malformed colour fails parsing', () {
    expect(
      () => TokenSpec.parse('${yamlSource}unknown: 1\n'),
      throwsFormatException,
    );
    expect(
      () => TokenSpec.parse(yamlSource.replaceFirst('"#0F1115"', '"0F1115"')),
      throwsFormatException,
    );
  });

  test('copyWith replaces only the given fields', () {
    const AlteriOneTokens tokens = AlteriOneTokens.dark;
    final AlteriOneTokens changed = tokens.copyWith(
      accent: const Color(0xFF00FF00),
      spacingMd: 20,
      fontWeightBold: FontWeight.w400,
    );
    expect(changed.accent, const Color(0xFF00FF00));
    expect(changed.spacingMd, 20);
    expect(changed.fontWeightBold, FontWeight.w400);
    expect(changed.background, tokens.background);
    expect(changed.fontSizeBody, tokens.fontSizeBody);
  });

  test('token instances compare by value', () {
    const AlteriOneTokens tokens = AlteriOneTokens.dark;
    expect(tokens.copyWith(), tokens);
    expect(tokens.copyWith().hashCode, tokens.hashCode);
    expect(tokens, isNot(tokens.copyWith(accent: const Color(0xFF00FF00))));
    expect(
      tokens.copyWith(accent: const Color(0xFF00FF00)).hashCode,
      isNot(tokens.hashCode),
    );
  });

  test('lerp interpolates and hits both endpoints', () {
    const AlteriOneTokens tokens = AlteriOneTokens.dark;
    final AlteriOneTokens other = tokens.copyWith(
      background: const Color(0xFFFFFFFF),
      spacingXs: 0,
      fontWeightRegular: FontWeight.w900,
    );

    final AlteriOneTokens start = tokens.lerp(other, 0);
    expect(start.background.toARGB32(), tokens.background.toARGB32());
    expect(start.spacingXs, tokens.spacingXs);
    expect(start.fontWeightRegular, tokens.fontWeightRegular);

    final AlteriOneTokens end = tokens.lerp(other, 1);
    expect(end.background.toARGB32(), other.background.toARGB32());
    expect(end.spacingXs, other.spacingXs);
    expect(end.fontWeightRegular, other.fontWeightRegular);

    final AlteriOneTokens middle = tokens.lerp(other, 0.5);
    expect(
      middle.spacingXs,
      closeTo((tokens.spacingXs + other.spacingXs) / 2, 0.0001),
    );
    expect(middle.background.toARGB32(), 0xFF87888A);
    expect(middle.fontWeightRegular, const FontWeight(650));
    expect(tokens.lerp(null, 0.5).background, tokens.background);
    expect(tokens.lerp(other, -1), tokens);
    expect(tokens.lerp(other, 2), other);
  });
}

String _cap(String value) =>
    '${value.substring(0, 1).toUpperCase()}${value.substring(1)}';

String _argbLiteral(int argb) =>
    '0x${argb.toRadixString(16).toUpperCase().padLeft(8, '0')}';

String _doubleLiteral(double value) => value == value.roundToDouble()
    ? value.toStringAsFixed(1)
    : value.toString();

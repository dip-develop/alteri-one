// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_design/tokens.dart';

/// The CSS custom property prefix for the design tokens.
///
/// `tokens.yaml` stays the single source: the generated CSS and the Dart
/// helpers below derive every name from the same [TokenSpec].
const String tokenCssPrefix = '--alteri';

/// Renders the token set as `:root` CSS custom properties.
///
/// Colours are `#RRGGBB`; spacing and radii are pixels; font sizes are
/// pixels; font weights are unitless numbers. The order is stable so the
/// output is deterministic for a given spec.
String renderTokensCss(TokenSpec spec) {
  final StringBuffer out = StringBuffer()
    ..writeln('$tokenCssPrefix-rule, :root {');
  for (final MapEntry<String, int> entry in spec.colors.entries) {
    out.writeln('  ${cssColorVar(entry.key)}: ${_hex(entry.value)};');
  }
  for (final MapEntry<String, double> entry in spec.spacing.entries) {
    out.writeln('  ${cssSpacingVar(entry.key)}: ${_px(entry.value)};');
  }
  for (final MapEntry<String, double> entry in spec.radii.entries) {
    out.writeln('  ${cssRadiusVar(entry.key)}: ${_px(entry.value)};');
  }
  for (final MapEntry<String, double> entry in spec.fontSizes.entries) {
    out.writeln('  ${cssFontSizeVar(entry.key)}: ${_px(entry.value)};');
  }
  for (final MapEntry<String, int> entry in spec.fontWeights.entries) {
    out.writeln('  ${cssFontWeightVar(entry.key)}: ${entry.value};');
  }
  out.writeln('}');
  return out.toString();
}

/// The colour role variable name for a token key such as `background`.
String cssColorVar(String role) => '$tokenCssPrefix-color-$role';

/// The spacing variable name for a token key such as `md`.
String cssSpacingVar(String step) => '$tokenCssPrefix-space-$step';

/// The radius variable name for a token key such as `sm`.
String cssRadiusVar(String size) => '$tokenCssPrefix-radius-$size';

/// The font size variable name for a token key such as `body`.
String cssFontSizeVar(String name) => '$tokenCssPrefix-font-size-$name';

/// The font weight variable name for a token key such as `bold`.
String cssFontWeightVar(String name) => '$tokenCssPrefix-font-weight-$name';

String _px(double value) {
  final String digits = value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();
  return '${digits}px';
}

String _hex(int argb) {
  final String rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
  return '#${rgb.toUpperCase()}';
}

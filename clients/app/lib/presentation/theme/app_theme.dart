// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_design/alteri_one_design.dart';
import 'package:material_ui/material_ui.dart';

/// Builds the client theme from the [AlteriOneTokens] design tokens.
///
/// The dark palette is the default. Widgets read the colour roles through
/// `Theme.of(context).extension<AlteriOneTokens>()`; no colour is written here.
ThemeData buildAppTheme({AlteriOneTokens tokens = AlteriOneTokens.dark}) {
  final ColorScheme colorScheme = ColorScheme.dark(
    primary: tokens.accent,
    onPrimary: tokens.background,
    secondary: tokens.accent,
    onSecondary: tokens.background,
    error: tokens.danger,
    onError: tokens.background,
    surface: tokens.surface,
    onSurface: tokens.textPrimary,
    onSurfaceVariant: tokens.textSecondary,
    outline: tokens.border,
  );
  return ThemeData(
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: tokens.background,
    canvasColor: tokens.background,
    cardColor: tokens.surface,
    dividerColor: tokens.border,
    hintColor: tokens.textSecondary,
    disabledColor: tokens.textSecondary,
    textTheme: _textTheme(tokens),
    dividerTheme: DividerThemeData(color: tokens.border, space: 1),
    extensions: <ThemeExtension<dynamic>>[tokens],
  );
}

TextTheme _textTheme(AlteriOneTokens tokens) {
  final TextTheme base = ThemeData(brightness: Brightness.dark).textTheme;
  return base.copyWith(
    bodyMedium: base.bodyMedium?.copyWith(
      color: tokens.textPrimary,
      fontSize: tokens.fontSizeBody,
    ),
    bodySmall: base.bodySmall?.copyWith(
      color: tokens.textSecondary,
      fontSize: tokens.fontSizeCaption,
    ),
    titleLarge: base.titleLarge?.copyWith(
      color: tokens.textPrimary,
      fontSize: tokens.fontSizeTitle,
      fontWeight: tokens.fontWeightMedium,
    ),
    headlineSmall: base.headlineSmall?.copyWith(
      color: tokens.textPrimary,
      fontSize: tokens.fontSizeHeading,
      fontWeight: tokens.fontWeightBold,
    ),
  );
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/presentation/theme/app_theme.dart';
import 'package:alteri_one_design/alteri_one_design.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('the theme is built from the design tokens', () {
    final ThemeData theme = buildAppTheme();
    expect(theme.brightness, Brightness.dark);
    expect(theme.extension<AlteriOneTokens>(), AlteriOneTokens.dark);
    expect(theme.colorScheme.primary, AlteriOneTokens.dark.accent);
    expect(theme.scaffoldBackgroundColor, AlteriOneTokens.dark.background);
  });

  test('token instances compare by value', () {
    const AlteriOneTokens tokens = AlteriOneTokens.dark;
    expect(tokens.copyWith(), tokens);
    expect(tokens.copyWith().hashCode, tokens.hashCode);
    expect(tokens, isNot(tokens.copyWith(background: const Color(0xFF000000))));
  });

  test('a caller can supply a different token set', () {
    final AlteriOneTokens tokens = AlteriOneTokens.dark.copyWith(
      accent: const Color(0xFF00FF00),
    );
    final ThemeData theme = buildAppTheme(tokens: tokens);
    expect(theme.extension<AlteriOneTokens>(), tokens);
    expect(theme.colorScheme.primary, const Color(0xFF00FF00));
  });

  testWidgets('Theme.of(context) exposes the tokens extension', (
    WidgetTester tester,
  ) async {
    AlteriOneTokens? seen;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (BuildContext context) {
            seen = Theme.of(context).extension<AlteriOneTokens>();
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(seen, AlteriOneTokens.dark);
  });
}

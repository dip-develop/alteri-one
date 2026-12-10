// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_design/tokens.dart';
import 'package:test/test.dart';

void main() {
  final String yamlSource = File('tokens.yaml').readAsStringSync();

  test('the pure entrypoint loads tokens.yaml', () {
    final TokenSpec spec = TokenSpec.parse(yamlSource);
    expect(spec.colors, hasLength(10));
    expect(spec.colors['background'], 0xFF0F1115);
    expect(spec.spacing['md'], 16);
    expect(spec.fontSizes['body'], 14);
    expect(spec.fontWeights['bold'], 700);
  });

  test('the pure entrypoint round-trips tokens.yaml to the generated file', () {
    final TokenSpec spec = TokenSpec.parse(yamlSource);
    expect(
      File('lib/src/tokens.g.dart').readAsStringSync(),
      renderTokensSource(spec),
    );
  });

  test('the pure entrypoint imports no Flutter library', () {
    for (final String path in <String>[
      'lib/tokens.dart',
      'lib/src/tokens_codegen.dart',
    ]) {
      final String source = File(path).readAsStringSync();
      expect(
        RegExp(
          r"^import '(package:(flutter|material_ui)/|dart:ui)",
          multiLine: true,
        ).hasMatch(source),
        isFalse,
        reason: '$path must stay pure Dart',
      );
    }
    expect(
      File('lib/tokens.dart').readAsStringSync(),
      isNot(contains('tokens.g.dart')),
      reason: 'the Flutter entrypoint is the only one exporting the tokens',
    );
  });
}

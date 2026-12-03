// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/src/config/lsp_schema.dart';
import 'package:test/test.dart';

void main() {
  group('LspConfig schema', () {
    // The section 28.2 example: a single `command` argv list.
    final goodConfig = <String, Object?>{
      'servers': {
        'dart': {
          'command': ['dart', 'language-server'],
          'languages': ['dart'],
          'root_markers': ['pubspec.yaml'],
          'permissions': ['process:dart'],
          'start': 'on_demand',
          'idle_shutdown': '10m',
        },
      },
    };

    test('validate accepts a good config', () async {
      final errors = await LspConfig.$schema.validate(goodConfig);
      expect(errors, isEmpty);
    });

    test('validate rejects an unknown key', () async {
      final config = <String, Object?>{
        'servers': {
          'dart': {
            'command': ['dart', 'language-server'],
            'unexpected': true,
          },
        },
      };

      final errors = await LspConfig.$schema.validate(config);
      expect(errors, isNotEmpty);
    });
  });
}

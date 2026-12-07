// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'presentation does not import the client, Flutter material, or colors',
    () {
      final Directory directory = Directory('lib/presentation');
      expect(directory.existsSync(), isTrue);

      final List<String> violations = <String>[];
      for (final FileSystemEntity entity in directory.listSync(
        recursive: true,
      )) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final String source = entity.readAsStringSync();
        if (source.contains('package:alteri_one_client')) {
          violations.add('${entity.path}: imports alteri_one_client');
        }
        if (source.contains('package:flutter/material.dart')) {
          violations.add('${entity.path}: imports flutter/material.dart');
        }
        if (RegExp(r'Color\(0x').hasMatch(source)) {
          violations.add('${entity.path}: hard-codes a Color(0x...)');
        }
      }

      expect(violations, isEmpty);
    },
  );
}

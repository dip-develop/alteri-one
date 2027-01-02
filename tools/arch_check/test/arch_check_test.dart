// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_arch_check/arch_check.dart';
import 'package:test/test.dart';

void main() {
  test('temp root violations', () {
    final tmp = Directory.systemTemp.createTempSync('arch_check_');
    try {
      final contractsDir = Directory('${tmp.path}/packages/contracts')
        ..createSync(recursive: true);
      File('${contractsDir.path}/pubspec.yaml')
          .writeAsStringSync('name: alteri_one_contracts\n');

      final coreDir = Directory('${tmp.path}/runtime/core')
        ..createSync(recursive: true);
      File('${coreDir.path}/pubspec.yaml').writeAsStringSync(
        'name: alteri_one_core\ndependencies:\n'
        '  alteri_one_contracts:\n    path: ../packages/contracts\n'
        '  http: ^1.0.0\n',
      );

      final appDir = Directory('${tmp.path}/clients/app')
        ..createSync(recursive: true);
      File('${appDir.path}/pubspec.yaml').writeAsStringSync(
        'name: alteri_one_app\ndependencies:\n'
        '  alteri_one_core:\n    path: ../../runtime/core\n',
      );

      final violations = ArchChecker().check(tmp);
      expect(
        violations,
        contains('runtime/core: dependency not allowed: http'),
      );
      expect(
        violations,
        contains('clients/app: dependency not allowed: alteri_one_core'),
      );
      expect(violations.length, 2);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('a tool/ helper package is not treated as a workspace member', () {
    final tmp = Directory.systemTemp.createTempSync('arch_check_tool_');
    try {
      final designDir = Directory('${tmp.path}/packages/design')
        ..createSync(recursive: true);
      File('${designDir.path}/pubspec.yaml').writeAsStringSync(
        'name: alteri_one_design\ndependencies:\n  material_ui: ^1.11.1\n',
      );

      final shimDir = Directory(
        '${tmp.path}/clients/site/tool/pure_override/material_ui',
      )..createSync(recursive: true);
      File('${shimDir.path}/pubspec.yaml')
          .writeAsStringSync('name: material_ui\n');

      expect(ArchChecker().check(tmp), isEmpty);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('a tool/ directory outside the site helper location is scanned', () {
    final tmp = Directory.systemTemp.createTempSync('arch_check_tool_other_');
    try {
      final designDir = Directory('${tmp.path}/packages/design')
        ..createSync(recursive: true);
      File('${designDir.path}/pubspec.yaml')
          .writeAsStringSync('name: alteri_one_design\n');

      final helperDir = Directory('${tmp.path}/packages/design/tool/helper')
        ..createSync(recursive: true);
      File('${helperDir.path}/pubspec.yaml')
          .writeAsStringSync('name: helper\ndependencies:\n  http: ^1.0.0\n');

      expect(
        ArchChecker().check(tmp),
        contains('packages/design/tool/helper: dependency not allowed: http'),
      );
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('app allows flutter_bloc and get_it but not core', () {
    final tmp = Directory.systemTemp.createTempSync('arch_check_app_');
    try {
      final coreDir = Directory('${tmp.path}/runtime/core')
        ..createSync(recursive: true);
      File('${coreDir.path}/pubspec.yaml')
          .writeAsStringSync('name: alteri_one_core\n');

      final appDir = Directory('${tmp.path}/clients/app')
        ..createSync(recursive: true);
      File('${appDir.path}/pubspec.yaml').writeAsStringSync(
        'name: alteri_one_app\ndependencies:\n'
        '  flutter_bloc: ^9.1.2\n'
        '  get_it: ^9.3.0\n'
        '  alteri_one_core:\n    path: ../../runtime/core\n',
      );

      final violations = ArchChecker().check(tmp);
      expect(
        violations,
        contains('clients/app: dependency not allowed: alteri_one_core'),
      );
      expect(
        violations.where((v) => v.contains('flutter_bloc')),
        isEmpty,
        reason: 'flutter_bloc is allowed for the client app',
      );
      expect(
        violations.where((v) => v.contains('get_it')),
        isEmpty,
        reason: 'get_it is allowed for the client app',
      );
      expect(violations.length, 1);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('site allows design, jaspr, and yaml but not other packages', () {
    final tmp = Directory.systemTemp.createTempSync('arch_check_site_');
    try {
      final designDir = Directory('${tmp.path}/packages/design')
        ..createSync(recursive: true);
      File('${designDir.path}/pubspec.yaml')
          .writeAsStringSync('name: alteri_one_design\n');
      final siteDir = Directory('${tmp.path}/clients/site')
        ..createSync(recursive: true);
      File('${siteDir.path}/pubspec.yaml').writeAsStringSync(
        'name: alteri_one_site\ndependencies:\n'
        '  alteri_one_design: ^0.2.0\n'
        '  jaspr: ^0.23.5\n'
        '  yaml: ^3.1.4\n'
        '  http: ^1.0.0\n',
      );
      final violations = ArchChecker().check(tmp);
      expect(
        violations,
        contains('clients/site: dependency not allowed: http'),
      );
      expect(violations.length, 1);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('current repo has no violations', () {
    var dir = Directory.current;
    while (dir.path != dir.parent.path &&
        !(Directory('${dir.path}/runtime').existsSync() &&
            Directory('${dir.path}/packages').existsSync())) {
      dir = dir.parent;
    }
    final violations = ArchChecker().check(dir);
    expect(violations, isEmpty);
  });
}

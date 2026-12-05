// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_docs_check/docs_check.dart';
import 'package:test/test.dart';

void main() {
  test('missing required file reported', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      final violations = DocsChecker().check(tmp);
      expect(violations, contains('missing required file: AGENTS.md'));
      expect(violations, contains('missing required file: CLAUDE.md'));
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('broken link reported', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File('${tmp.path}/README.md').writeAsStringSync('see [x](missing.md)');
      final violations = DocsChecker().check(tmp);
      expect(violations, contains('broken link in README.md: missing.md'));
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('valid anchor resolves, including a duplicate heading', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File('${tmp.path}/other.md').writeAsStringSync(
        '# Other\n\n## Section One\n\n## Duplicate\n\n## Duplicate\n',
      );
      File('${tmp.path}/README.md').writeAsStringSync(
        'see [one](other.md#section-one) and [dup](other.md#duplicate-1)',
      );
      final violations = DocsChecker().check(tmp);
      expect(violations.where((v) => v.contains('broken anchor')), isEmpty);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('a punctuation heading slug keeps one hyphen per space', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File('${tmp.path}/other.md').writeAsStringSync('# Part 1 — HTTP\n');
      File('${tmp.path}/README.md')
          .writeAsStringSync('see [h](other.md#part-1--http)');
      final violations = DocsChecker().check(tmp);
      expect(violations.where((v) => v.contains('broken anchor')), isEmpty);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('a backticked heading anchor drops the backticks', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File('${tmp.path}/other.md').writeAsStringSync('## Use `dart test`\n');
      File('${tmp.path}/README.md')
          .writeAsStringSync('see [h](other.md#use-dart-test)');
      final violations = DocsChecker().check(tmp);
      expect(violations.where((v) => v.contains('broken anchor')), isEmpty);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('an indented hash line is code, not a heading anchor', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File('${tmp.path}/other.md')
          .writeAsStringSync('## Real\n\n    # Not a heading\n');
      File('${tmp.path}/README.md')
          .writeAsStringSync('[a](other.md#real) [b](other.md#not-a-heading)');
      final violations = DocsChecker().check(tmp);
      final broken = violations.where((v) => v.contains('broken anchor'));
      expect(broken, ['broken anchor in README.md: other.md#not-a-heading']);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('missing anchor reported', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File('${tmp.path}/other.md').writeAsStringSync('## Section One\n');
      File('${tmp.path}/README.md')
          .writeAsStringSync('see [x](other.md#missing)');
      final violations = DocsChecker().check(tmp);
      expect(
        violations,
        contains('broken anchor in README.md: other.md#missing'),
      );
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('same-file anchor resolves', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File(
        '${tmp.path}/README.md',
      ).writeAsStringSync('# Top\n\n## Section One\n\nsee [x](#section-one)');
      final violations = DocsChecker().check(tmp);
      expect(violations.where((v) => v.contains('broken anchor')), isEmpty);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('external and empty-fragment links are skipped', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      File('${tmp.path}/AGENTS.md').writeAsStringSync('ok');
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('ok');
      File('${tmp.path}/README.md').writeAsStringSync(
        '[a](https://example.com/page#frag) [b](mailto:x@example.com) [c](#)',
      );
      final violations = DocsChecker().check(tmp);
      expect(violations.where((v) => v.contains('broken')), isEmpty);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('forbidden term reported', () {
    final tmp = Directory.systemTemp.createTempSync('docs_check_');
    try {
      Directory('${tmp.path}/docs/spec').createSync(recursive: true);
      File('${tmp.path}/docs/spec/forbidden-glossary.md').writeAsStringSync(
        '| Term | Reason |\n|---|---|\n| `FooBar` | nope |\n',
      );
      File('${tmp.path}/lib.dart').writeAsStringSync('var x = "FooBar";');
      // create required files to reduce noise? not needed for contains
      final violations = DocsChecker().check(tmp);
      expect(
        violations.any((v) => v.contains("forbidden term 'FooBar'")),
        isTrue,
      );
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}

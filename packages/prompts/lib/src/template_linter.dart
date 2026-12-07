// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'errors.dart';

/// Enforces the template rules of `docs/spec/prompts-config.md` section 13.2.
///
/// A template may emit raw text with triple braces only for a variable whose
/// name starts with `untrusted_`. The caller wraps an untrusted fragment with
/// the run boundary before it reaches the renderer; the template only places
/// the already-wrapped value, it never builds a delimiter.
final class TemplateLinter {
  /// Creates a linter.
  const new();

  static final RegExp _tripleMustache = RegExp(r'\{\{\{([\s\S]*?)\}\}\}');
  static final RegExp _eachBlock = RegExp(
    r'\{\{#each\b[\s\S]*?\}\}([\s\S]*?)\{\{/each\}\}',
  );
  static final RegExp _leadingMarker = RegExp(r'^[~#/>!&]+');
  static final RegExp _trailingMarker = RegExp(r'[~]+$');

  /// Returns every violation in [template], empty when the template is valid.
  List<String> lint(String template) {
    final violations = <String>[];

    final eachBodies = <_Range>[
      for (final block in _eachBlock.allMatches(template))
        _Range(
          block.start + block.group(0)!.indexOf(block.group(1) ?? ''),
          block.start +
              block.group(0)!.indexOf(block.group(1) ?? '') +
              (block.group(1) ?? '').length,
        ),
    ];

    for (final match in _tripleMustache.allMatches(template)) {
      if (eachBodies.any((range) => range.contains(match.start))) continue;
      final name = _expressionName(match.group(1) ?? '');
      if (!name.startsWith('untrusted_')) {
        violations.add(
          'triple braces are allowed only for an untrusted_ variable, '
          'found "{{{$name}}}" (docs/spec/prompts-config.md section 13.2)',
        );
      }
    }

    for (final range in eachBodies) {
      final body = template.substring(range.start, range.end);
      for (final match in _tripleMustache.allMatches(body)) {
        final name = _expressionName(match.group(1) ?? '');
        if (!name.startsWith('untrusted_')) {
          violations.add(
            'an each block may emit raw text only for an untrusted_ variable, '
            'found "{{{$name}}}" inside {{#each}} '
            '(docs/spec/prompts-config.md section 13.2)',
          );
        }
      }
    }

    return violations;
  }

  /// Throws [PromptFormatException] when [template] breaks a rule.
  void check(String template) {
    final violations = lint(template);
    if (violations.isEmpty) return;
    throw PromptFormatException(violations.join('\n'));
  }

  static String _expressionName(String body) {
    final trimmed = body.trim();
    final withoutMarkers = trimmed
        .replaceFirst(_leadingMarker, '')
        .replaceFirst(_trailingMarker, '');
    final firstToken = withoutMarkers.split(RegExp(r'\s+')).first;
    return firstToken;
  }
}

final class _Range {
  const new(this.start, this.end);

  final int start;
  final int end;

  bool contains(int offset) => offset >= start && offset < end;
}

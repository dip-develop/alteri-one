// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:path/path.dart' as p;

/// Verifies that documentation links resolve, that forbidden terms from
/// `docs/spec/forbidden-glossary.md` are absent, and that `AGENTS.md` and
/// `CLAUDE.md` exist in the required directories.
class DocsChecker {
  /// Returns a list of violation descriptions. Empty when all rules hold.
  List<String> check(Directory root) {
    final rootPath = p.normalize(root.path);
    final violations = <String>[];

    // 1. Required AGENTS.md and CLAUDE.md in root and group directories.
    const requiredDirs = <String>[
      '',
      'packages',
      'providers',
      'extensions',
      'runtime',
      'runtime/core',
      'clients',
      'e2e',
      'tools',
    ];
    for (final relDir in requiredDirs) {
      final dir = Directory(
        relDir.isEmpty ? rootPath : p.join(rootPath, relDir),
      );
      for (final name in const ['AGENTS.md', 'CLAUDE.md']) {
        final file = File(p.join(dir.path, name));
        if (!file.existsSync()) {
          final rel = relDir.isEmpty ? name : '$relDir/$name';
          violations.add('missing required file: $rel');
        }
      }
    }

    // 2. Broken inline links and anchors in Markdown files.
    final anchorCache = <String, Set<String>>{};
    final mdFiles = <File>[];
    _collectFiles(root, mdFiles, (f) => f.path.toLowerCase().endsWith('.md'));
    for (final md in mdFiles) {
      final rel = p
          .relative(md.path, from: rootPath)
          .split(p.separator)
          .join('/');
      String content;
      try {
        content = md.readAsStringSync();
      } catch (_) {
        continue;
      }
      final dir = md.parent;
      for (final match in RegExp(
        r'\[([^\]]*)\]\(([^)]*)\)',
      ).allMatches(content)) {
        final target = match.group(2)!;
        final trimmed = target.trim();
        if (trimmed.isEmpty) continue;
        final lower = trimmed.toLowerCase();
        if (lower.startsWith('http://') ||
            lower.startsWith('https://') ||
            lower.startsWith('mailto:')) {
          continue;
        }
        final hash = trimmed.indexOf('#');
        final pathPart = (hash >= 0 ? trimmed.substring(0, hash) : trimmed)
            .split('?')
            .first
            .trim();
        final fragment = hash >= 0
            ? trimmed.substring(hash + 1).split('?').first.trim()
            : '';
        File? targetFile;
        if (pathPart.isEmpty) {
          targetFile = md;
        } else {
          final resolved = p.normalize(p.join(dir.path, pathPart));
          final file = File(resolved);
          if (file.existsSync()) {
            targetFile = file;
          } else if (!Directory(resolved).existsSync()) {
            violations.add('broken link in $rel: $target');
            continue;
          }
        }
        if (fragment.isEmpty || targetFile == null) continue;
        if (!targetFile.path.toLowerCase().endsWith('.md')) continue;
        final anchors = anchorCache.putIfAbsent(
          p.normalize(targetFile.path),
          () => _headingAnchors(targetFile!),
        );
        var decoded = fragment;
        try {
          decoded = Uri.decodeComponent(fragment);
        } catch (_) {
          // keep the raw fragment when it is not valid percent-encoding
        }
        if (!anchors.contains(fragment) && !anchors.contains(decoded)) {
          violations.add('broken anchor in $rel: $target');
        }
      }
    }

    // 3. Forbidden terms from the glossary.
    const glossaryRel = 'docs/spec/forbidden-glossary.md';
    final glossaryFile = File(
      p.join(rootPath, 'docs', 'spec', 'forbidden-glossary.md'),
    );
    final terms = <String>[];
    if (glossaryFile.existsSync()) {
      try {
        terms.addAll(_parseGlossary(glossaryFile));
      } catch (_) {
        // ignore
      }
    }
    if (terms.isNotEmpty) {
      final allFiles = <File>[];
      _collectFiles(root, allFiles, (_) => true);
      for (final file in allFiles) {
        final rel = p
            .relative(file.path, from: rootPath)
            .split(p.separator)
            .join('/');
        if (rel == glossaryRel) continue;
        if (rel.toLowerCase().endsWith('.md')) continue;
        String content;
        try {
          content = file.readAsStringSync();
        } catch (_) {
          continue;
        }
        final lower = content.toLowerCase();
        for (final term in terms) {
          if (term.isEmpty) continue;
          if (lower.contains(term.toLowerCase())) {
            violations.add("forbidden term '$term' in $rel");
          }
        }
      }
    }

    return violations;
  }

  /// GitHub-style heading anchors: lowercase, punctuation and backticks
  /// removed, spaces to hyphens, with `-1`, `-2` suffixes for duplicates.
  static Set<String> _headingAnchors(File file) {
    final anchors = <String>{};
    final seen = <String, int>{};
    var inFence = false;
    List<String> lines;
    try {
      lines = file.readAsLinesSync();
    } catch (_) {
      return anchors;
    }
    for (final line in lines) {
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
        inFence = !inFence;
        continue;
      }
      if (inFence) continue;
      // Four or more leading spaces start an indented code block on GitHub, so
      // a `#` there is literal text, not a heading.
      if (line.startsWith('\t') || line.length - trimmed.length >= 4) continue;
      final match = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmed);
      if (match == null) continue;
      var text = match.group(2)!.replaceFirst(RegExp(r'\s+#+\s*$'), '');
      text = text.replaceAllMapped(
        RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
        (m) => m.group(1) ?? '',
      );
      final slug = _slugify(text);
      if (slug.isEmpty) continue;
      final count = seen[slug] ?? 0;
      anchors.add(count == 0 ? slug : '$slug-$count');
      seen[slug] = count + 1;
    }
    return anchors;
  }

  static String _slugify(String text) {
    var value = text.trim().toLowerCase();
    value = value.replaceAll(RegExp(r'<[^>]*>'), '');
    value = value.replaceAll(RegExp(r'[^a-z0-9_\s-]'), '');
    // GitHub maps each literal space to one hyphen, so two spaces stay two
    // hyphens (`Part 1 — HTTP` -> `part-1--http`); collapsing runs would not
    // match its anchors.
    value = value.replaceAll(' ', '-');
    return value;
  }

  static void _collectFiles(
    Directory dir,
    List<File> out,
    bool Function(File) accept,
  ) {
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync();
    } catch (_) {
      return;
    }
    for (final entity in entries) {
      final name = p.basename(entity.path);
      if (entity is Directory) {
        if (name == '.dart_tool' || name == 'build' || name == '.git') {
          continue;
        }
        _collectFiles(entity, out, accept);
      } else if (entity is File && accept(entity)) {
        out.add(entity);
      }
    }
  }

  static List<String> _parseGlossary(File file) {
    final lines = file.readAsLinesSync();
    var start = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].contains('|')) {
        start = i;
        break;
      }
    }
    if (start < 0) return const [];
    final block = <String>[];
    for (var i = start; i < lines.length; i++) {
      if (!lines[i].contains('|')) break;
      block.add(lines[i]);
    }
    if (block.length < 3) return const [];
    final seen = <String>{};
    final terms = <String>[];
    for (var i = 2; i < block.length; i++) {
      final line = block[i];
      final cells = line.split('|');
      String first;
      if (line.trim().startsWith('|') && cells.length >= 2) {
        first = cells[1];
      } else {
        first = cells.first;
      }
      final term = first.replaceAll('`', '').trim();
      if (term.isEmpty) continue;
      if (seen.add(term.toLowerCase())) {
        terms.add(term);
      }
    }
    return terms;
  }
}

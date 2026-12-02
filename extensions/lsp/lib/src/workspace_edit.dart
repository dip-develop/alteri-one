// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'dart:convert';

import 'plan_store.dart';

/// Parses an LSP `WorkspaceEdit` result into per-file [LspTextEdit] lists
/// (docs/spec/integrations-lsp-mcp.md §28.2).
///
/// Only the `changes` form is understood: a map of document URI to an array of
/// text edits. The `documentChanges` form (mixed operations) is not used in the
/// MVP; an edit that only carries `documentChanges` yields an empty map so the
/// caller reports "no changes" rather than guessing.
Map<String, List<LspTextEdit>> parseWorkspaceEdit(Map<String, Object?> result) {
  final changes = result['changes'];
  if (changes is! Map) return <String, List<LspTextEdit>>{};
  final edits = <String, List<LspTextEdit>>{};
  for (final entry in changes.entries) {
    final uri = entry.key;
    final path = _pathFromUri('$uri');
    if (path == null) continue;
    final list = entry.value;
    if (list is! List) continue;
    final parsed = <LspTextEdit>[];
    for (final item in list) {
      final edit = _parseTextEdit(item);
      if (edit != null) parsed.add(edit);
    }
    if (parsed.isNotEmpty) edits[path] = parsed;
  }
  return edits;
}

LspTextEdit? _parseTextEdit(Object? item) {
  if (item is! Map) return null;
  final range = item['range'];
  if (range is! Map) return null;
  final start = range['start'];
  final end = range['end'];
  if (start is! Map || end is! Map) return null;
  final newText = item['newText'];
  if (newText is! String) return null;
  final startLine = start['line'];
  final startChar = start['character'];
  final endLine = end['line'];
  final endChar = end['character'];
  if (startLine is! int ||
      startChar is! int ||
      endLine is! int ||
      endChar is! int) {
    return null;
  }
  return LspTextEdit(
    startLine: startLine,
    startCharacter: startChar,
    endLine: endLine,
    endCharacter: endChar,
    newText: newText,
  );
}

/// Applies [edits] to [content] and returns the new text.
///
/// Edits are applied from the end of the file backwards so an earlier edit's
/// offsets are not shifted by a later one. Positions are treated as UTF-16 code
/// unit offsets within a line, matching the default LSP position encoding.
String applyTextEdits(String content, List<LspTextEdit> edits) {
  final sorted = List<LspTextEdit>.of(edits)
    ..sort((a, b) {
      final byLine = b.startLine.compareTo(a.startLine);
      return byLine != 0
          ? byLine
          : b.startCharacter.compareTo(a.startCharacter);
    });
  var result = content;
  for (final edit in sorted) {
    final start = _offsetAt(result, edit.startLine, edit.startCharacter);
    final end = _offsetAt(result, edit.endLine, edit.endCharacter);
    if (start == null || end == null || start > end) continue;
    result = result.replaceRange(start, end, edit.newText);
  }
  return result;
}

int? _offsetAt(String text, int line, int character) {
  var currentLine = 0;
  var lineStart = 0;
  for (var i = 0; i < text.length; i++) {
    if (currentLine == line) break;
    if (text.codeUnitAt(i) == 10) {
      currentLine++;
      lineStart = i + 1;
    }
  }
  if (currentLine != line) return null;
  final offset = lineStart + character;
  return offset <= text.length ? offset : null;
}

String? _pathFromUri(String uri) {
  final parsed = Uri.tryParse(uri);
  if (parsed == null || parsed.scheme != 'file') return null;
  return parsed.toFilePath();
}

/// Decodes a JSON string result back to a map, or `null` when it is not one.
Map<String, Object?>? decodeJsonObject(Object? value) {
  if (value is Map<String, Object?>) return value;
  if (value is String) {
    final decoded = jsonDecode(value);
    if (decoded is Map<String, Object?>) return decoded;
  }
  return null;
}

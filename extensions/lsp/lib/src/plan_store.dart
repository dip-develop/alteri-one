// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'package:alteri_one_sdk/alteri_one_sdk.dart';

// The store takes named parameters that differ from the private field names, so
// initializing formals cannot be used.
// ignore_for_file: prefer_initializing_formals

/// One stored edit plan produced by `lsp__rename_plan` or `lsp__code_actions`
/// (docs/spec/integrations-lsp-mcp.md §28.2).
///
/// A plan is a `WorkspaceEdit` keyed by file path, together with the hash of
/// each affected file at the time the plan was created. `lsp__apply_edit`
/// re-hashes the files and rejects the plan when any changed (a stale plan).
final class LspEditPlan {
  /// Creates the plan for [edits] with the recorded [hashes].
  const new({required this.planId, required this.edits, required this.hashes});

  /// The identifier the model passes back to `lsp__apply_edit`.
  final String planId;

  /// The text edits per absolute file path.
  final Map<String, List<LspTextEdit>> edits;

  /// The content hash of each affected file when the plan was created.
  final Map<String, String> hashes;
}

/// One replacement in a file: the half-open range and the new text
/// (docs/spec/integrations-lsp-mcp.md §28.2).
final class LspTextEdit {
  /// Creates the edit replacing [start, [end] with [newText].
  const new({
    required this.startLine,
    required this.startCharacter,
    required this.endLine,
    required this.endCharacter,
    required this.newText,
  });

  /// The start line (zero-based).
  final int startLine;

  /// The start character (zero-based, in the negotiated encoding).
  final int startCharacter;

  /// The end line (zero-based).
  final int endLine;

  /// The end character (zero-based, in the negotiated encoding).
  final int endCharacter;

  /// The replacement text.
  final String newText;
}

/// An in-run store of edit plans keyed by `plan_id`
/// (docs/spec/integrations-lsp-mcp.md §28.2).
///
/// The store lives for one run: a plan created by `lsp__rename_plan` is applied
/// by `lsp__apply_edit` in the same run and never survives it. The model can
/// only reference a plan by its `plan_id`; it cannot supply its own
/// `WorkspaceEdit`.
final class LspPlanStore {
  final Map<String, LspEditPlan> _plans = <String, LspEditPlan>{};
  var _seq = 0;

  /// Stores [edits] read from [host] and returns the new plan's `plan_id`.
  ///
  /// The hash of every affected file is captured now, so a later change to any
  /// of them makes the plan stale.
  Future<String> store({
    required Map<String, List<LspTextEdit>> edits,
    required HostClient host,
  }) async {
    final hashes = <String, String>{};
    for (final path in edits.keys) {
      hashes[path] = hashContent(await host.read(path));
    }
    final planId = 'plan${_seq++}';
    _plans[planId] = LspEditPlan(planId: planId, edits: edits, hashes: hashes);
    return planId;
  }

  /// Returns the stored plan for [planId], or `null` when it is unknown.
  LspEditPlan? lookup(String planId) => _plans[planId];

  /// Removes the stored plan for [planId] after it is applied.
  void remove(String planId) => _plans.remove(planId);

  /// The number of plans stored so far.
  int get length => _plans.length;
}

/// A stable, non-cryptographic content hash (FNV-1a, 64-bit) used only to
/// detect that a file changed since a plan was created.
///
/// FNV-1a is used instead of a cryptographic digest to avoid a dependency on
/// `package:crypto`, which the extension may not use (extensions/AGENTS.md);
/// a collision would at worst apply a stale plan, and the affected files are
/// re-read and rewritten atomically per file.
String hashContent(String content) {
  var hash = 0xcbf29ce484222325;
  for (final codeUnit in content.codeUnits) {
    hash ^= codeUnit;
    hash = (hash * 0x100000001b3) & 0xffffffffffffffff;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

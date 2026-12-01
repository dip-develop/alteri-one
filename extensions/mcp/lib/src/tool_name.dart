// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

/// Canonical tool-name construction for MCP tools
/// (docs/spec/integrations-lsp-mcp.md §28.3).
library;

/// The canonical tool-name prefix for MCP tools: `mcp__{server}_{tool}`.
const String mcpToolPrefix = 'mcp__';

/// The maximum length of a canonical tool name (docs/spec/extensions.md §11.5):
/// characters `[a-z0-9_]`, up to 48 characters.
const int maxToolNameLength = 48;

/// Normalizes an MCP [server] and [tool] name into a canonical AlteriOne tool
/// name `mcp__{server}_{tool}`.
///
/// Both parts are lower-cased and reduced to `[a-z0-9_]`. If the result exceeds
/// [maxToolNameLength] a short stable hash of the untruncated name is appended
/// so distinct long names never collide (docs/spec/integrations-lsp-mcp.md
/// §28.3). A collision between two different `(server, tool)` pairs that
/// normalize to the same name is a load error reported by the registry, not
/// here.
String normalizeToolName(String server, String tool) {
  final normalizedServer = _normalize(server);
  final normalizedTool = _normalize(tool);
  final full = '$mcpToolPrefix${normalizedServer}_$normalizedTool';
  if (full.length <= maxToolNameLength) {
    return full;
  }
  final hash = _shortHash(full);
  // Fit the readable body and the disambiguating hash within the limit.
  final budget = maxToolNameLength - mcpToolPrefix.length - hash.length - 1;
  final body = full.substring(
    mcpToolPrefix.length,
    mcpToolPrefix.length + budget,
  );
  return '$mcpToolPrefix${body}_$hash';
}

String _normalize(String value) {
  final buffer = StringBuffer();
  for (final rune in value.toLowerCase().runes) {
    final ch = String.fromCharCode(rune);
    buffer.write(_allowedChars.contains(ch) ? ch : '_');
  }
  return buffer.toString();
}

const _allowedChars = 'abcdefghijklmnopqrstuvwxyz0123456789_';

/// A short, stable hex prefix of a 32-bit FNV-1a hash of [value].
///
/// FNV-1a is used instead of a cryptographic digest to avoid a direct
/// dependency on `package:crypto`; collisions here are already prevented by the
/// registry's load-time uniqueness check, so the hash only needs to spread long
/// names, not resist an adversary.
String _shortHash(String value) {
  var hash = 0x811c9dc5;
  for (final byte in value.codeUnits) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

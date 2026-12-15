// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../domain/app_config.dart';

/// The base URL used when no `ALTERIONE_BASE_URL` is supplied.
const String defaultBaseUrl = 'http://127.0.0.1:4242';

/// Resolves the app config from raw environment values.
///
/// Pure and platform-free so the io and web sources share it and tests can
/// call it directly. The token file wins over the fallback token; a missing or
/// empty file falls back to [token], and no token at all leaves
/// [AppConfig.token] `null`, which the shell renders as an explicit
/// unauthorized state instead of crashing.
AppConfig resolveAppConfig({
  required String baseUrl,
  String? token,
  String? tokenFile,
  String Function(String path)? readFile,
  bool isMobile = false,
}) {
  final String? fileToken = _readToken(tokenFile, readFile);
  final String? chosen = fileToken != null && fileToken.isNotEmpty
      ? fileToken
      : _nonEmpty(token);
  return AppConfig(
    baseUrl: normalizeBaseUrl(baseUrl),
    token: chosen,
    isMobile: isMobile,
  );
}

/// Reads the token file, returning `null` when the path is absent, empty, or
/// unreadable. A permission error or a directory must not crash startup, so the
/// failure degrades to the explicit null-token state.
String? _readToken(String? tokenFile, String Function(String path)? readFile) {
  if (tokenFile == null || readFile == null) return null;
  try {
    return readFile(tokenFile).trim();
  } on Exception {
    return null;
  }
}

/// Trims [value], falls back to [defaultBaseUrl] when empty, and removes a
/// trailing slash so `AppConfig.diagnostics` is stable.
Uri normalizeBaseUrl(String value) {
  final String trimmed = value.trim();
  final Uri parsed = Uri.parse(trimmed.isEmpty ? defaultBaseUrl : trimmed);
  final String path = parsed.path;
  final String normalized = path == '/'
      ? ''
      : path.endsWith('/')
      ? path.substring(0, path.length - 1)
      : path;
  return parsed.replace(path: normalized);
}

String? _nonEmpty(String? value) {
  if (value == null) return null;
  final String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The daemon address and bearer token the client runs against.
///
/// The token is intentionally kept out of [toString] and [diagnostics]: a
/// diagnostics copy shows the base URL only, never the secret.
final class AppConfig {
  /// Creates a config for [baseUrl] and an optional bearer [token].
  const new({required this.baseUrl, this.token, this.isMobile = false});

  /// The daemon base URL, for example `http://127.0.0.1:4242`.
  final Uri baseUrl;

  /// The bearer token, or `null` when none was supplied.
  final String? token;

  /// Whether the platform is mobile (Android or iOS).
  final bool isMobile;

  /// Whether a non-empty token is available.
  bool get hasToken => token != null && token!.isNotEmpty;

  /// The text safe to copy into a bug report: the base URL, never the token.
  String get diagnostics => 'base_url: $baseUrl';

  @override
  String toString() =>
      'AppConfig(baseUrl: $baseUrl, token: ${hasToken ? '<redacted>' : '<none>'})';
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../domain/app_config.dart';
import 'config_resolver.dart';

/// The web config source.
///
/// The web build is deferred to M11: there is no token file on the web, so this
/// returns the same-origin defaults with `ALTERIONE_TOKEN` as the only token
/// input.
Future<AppConfig> loadAppConfig() => Future<AppConfig>.value(
  resolveAppConfig(
    baseUrl: const String.fromEnvironment('ALTERIONE_BASE_URL'),
    token: _value(const String.fromEnvironment('ALTERIONE_TOKEN')),
  ),
);

String? _value(String raw) => raw.isEmpty ? null : raw;

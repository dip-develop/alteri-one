// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import '../domain/app_config.dart';
import 'config_resolver.dart';

/// Loads the config from `--dart-define` values, reading the token file when
/// `ALTERIONE_TOKEN_FILE` is set.
///
/// The file is read here, not printed: the shell only ever shows the base URL.
Future<AppConfig> loadAppConfig() => Future<AppConfig>.value(
  resolveAppConfig(
    baseUrl: const String.fromEnvironment('ALTERIONE_BASE_URL'),
    tokenFile: _value(const String.fromEnvironment('ALTERIONE_TOKEN_FILE')),
    token: _value(const String.fromEnvironment('ALTERIONE_TOKEN')),
    readFile: _readFile,
    isMobile: Platform.isAndroid || Platform.isIOS,
  ),
);

String? _value(String raw) => raw.isEmpty ? null : raw;

String _readFile(String path) {
  final File file = File(path);
  if (!file.existsSync()) return '';
  return file.readAsStringSync();
}

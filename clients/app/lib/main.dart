// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'data/config_source.dart';
import 'di/injection.dart';
import 'domain/app_config.dart';

/// Loads the config, initializes the container, and runs the shell.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final AppConfig config = await loadAppConfig();
  configureApp(
    environment: const String.fromEnvironment(
      'ALTERIONE_ENV',
      defaultValue: 'prod',
    ),
    config: config,
  );
  runApp(const AlteriOneApp());
}

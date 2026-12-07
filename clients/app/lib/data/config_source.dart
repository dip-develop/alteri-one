// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../domain/app_config.dart';
import 'config_source_stub.dart'
    if (dart.library.io) 'config_source_io.dart'
    as platform;

export 'config_resolver.dart';

/// Loads the app config from the build-time environment of the current
/// platform.
///
/// On desktop and mobile the io source reads `ALTERIONE_TOKEN_FILE` and falls
/// back to `ALTERIONE_TOKEN`; on the web it returns the same-origin defaults
/// (deferred to M11). See `clients/app/README.md`.
Future<AppConfig> loadAppConfig() => platform.loadAppConfig();

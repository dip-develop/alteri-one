// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/app_config.dart';

/// Third-party registrations for the client container.
@module
abstract class AppClientModule {
  /// The REST and SSE client bound to the daemon [AppConfig.baseUrl] and token.
  @lazySingleton
  AlteriOneClient alteriOneClient(AppConfig config) =>
      AlteriOneClient(baseUrl: config.baseUrl, token: config.token);
}

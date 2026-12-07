// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:get_it/get_it.dart';
import 'package:injectable/injectable.dart';

import '../domain/app_config.dart';
import 'injection.config.dart';

/// The client's container.
final GetIt getIt = GetIt.instance;

/// Initializes the client container for [environment] (`dev`, `prod`, or
/// `test`) with [config].
///
/// [AppConfig] carries the values that cannot be constructed by the generator
/// (the daemon URL and the token), so it is registered as an instance before
/// the generated registrations resolve it.
@InjectableInit()
void configureApp({required String environment, required AppConfig config}) {
  getIt.registerSingleton<AppConfig>(config);
  getIt.init(environment: environment);
}

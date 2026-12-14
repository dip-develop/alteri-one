// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/extension_info.dart';
import '../domain/extensions_error.dart';

/// The extension operations the shell needs, expressed in [ExtensionInfo] so
/// presentation code never imports `alteri_one_client`.
abstract interface class ExtensionsRepository {
  /// Lists the registered extensions via `GET /v1/extensions`.
  Future<List<ExtensionInfo>> listExtensions();
}

/// An [ExtensionsRepository] over the REST client.
@LazySingleton(as: ExtensionsRepository)
final class ApiExtensionsRepository implements ExtensionsRepository {
  new(this._client);

  final AlteriOneClient _client;

  @override
  Future<List<ExtensionInfo>> listExtensions() => _guard(
    () async =>
        (await _client.listExtensions()).map(_map).toList(growable: false),
  );

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on ApiException catch (error) {
      throw _translate(error);
    } on Object {
      throw const ExtensionsFailure('the daemon is unreachable');
    }
  }

  static ExtensionsError _translate(ApiException error) =>
      switch (error.statusCode) {
        401 || 403 => const ExtensionsReadOnlyError(),
        >= 500 => const ExtensionsFailure(
          'the daemon could not complete the request',
        ),
        _ => ExtensionsFailure(error.message),
      };

  static ExtensionInfo _map(ExtensionView view) => ExtensionInfo(
    id: view.id,
    state: _state(view.state),
    stateName: view.state,
  );

  static ExtensionState _state(String name) => switch (name) {
    'loaded' => ExtensionState.loaded,
    'draining' => ExtensionState.draining,
    'crashed' => ExtensionState.crashed,
    'stopped' => ExtensionState.stopped,
    _ => ExtensionState.unknown,
  };
}

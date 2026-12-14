// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/read_only_notice.dart';
import '../domain/trigger_error.dart';
import '../domain/trigger_info.dart';

/// The trigger operations the shell needs, expressed in [TriggerInfo] so
/// presentation code never imports `alteri_one_client`.
abstract interface class TriggersRepository {
  /// Lists the loaded triggers via `GET /v1/triggers`.
  Future<List<TriggerInfo>> listTriggers();

  /// Enables or disables trigger [id] via `PATCH /v1/triggers/{id}` and returns
  /// the trigger in its new state.
  Future<TriggerInfo> setEnabled(String id, bool enabled);
}

/// A [TriggersRepository] over the REST client.
@LazySingleton(as: TriggersRepository)
final class ApiTriggersRepository implements TriggersRepository {
  new(this._client);

  final AlteriOneClient _client;

  @override
  Future<List<TriggerInfo>> listTriggers() => _guard(
    () async =>
        (await _client.listTriggers()).map(_map).toList(growable: false),
    readOnlyMessage: readOnlyNotice,
  );

  @override
  Future<TriggerInfo> setEnabled(String id, bool enabled) => _guard(
    () async => _map(await _client.setTriggerEnabled(id, enabled)),
    readOnlyMessage: triggerAdminReadOnlyNotice,
  );

  static Future<T> _guard<T>(
    Future<T> Function() call, {
    required String readOnlyMessage,
  }) async {
    try {
      return await call();
    } on ApiException catch (error) {
      throw _translate(error, readOnlyMessage);
    } on Object {
      throw const TriggerFailure('the daemon is unreachable');
    }
  }

  static TriggerError _translate(ApiException error, String readOnlyMessage) =>
      switch (error.statusCode) {
        401 || 403 => TriggerReadOnlyError(readOnlyMessage),
        >= 500 => const TriggerFailure(
          'the daemon could not complete the request',
        ),
        _ => TriggerFailure(error.message),
      };

  static TriggerInfo _map(TriggerView view) => TriggerInfo(
    id: view.id,
    profile: view.profile,
    enabled: view.enabled,
    lastFired: view.lastFired,
    nextFire: view.nextFire,
  );
}

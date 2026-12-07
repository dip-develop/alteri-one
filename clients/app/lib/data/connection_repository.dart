// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:injectable/injectable.dart';

import '../domain/app_config.dart';
import '../domain/connection_error.dart';

/// The connection operations the shell needs, expressed in domain terms so
/// presentation code does not import `alteri_one_client`.
abstract interface class ConnectionRepository {
  /// The daemon base URL, safe to display.
  Uri get baseUrl;

  /// Reads `GET /v1/info`.
  Future<ServerInfo> getInfo();

  /// Validates [info]'s protocol major version.
  void verifyVersion(ServerInfo info);

  /// Reads `GET /v1/health`.
  Future<String> health();

  /// Subscribes to the daemon event stream, replaying from [since].
  Stream<AgentEvent> events({int? since});
}

/// A [ConnectionRepository] over the REST and SSE client.
@LazySingleton(as: ConnectionRepository)
final class ApiConnectionRepository implements ConnectionRepository {
  new(this._client, this._config);

  final AlteriOneClient _client;
  final AppConfig _config;

  @override
  Uri get baseUrl => _config.baseUrl;

  @override
  Future<ServerInfo> getInfo() async {
    try {
      return await _client.getInfo();
    } on ApiException catch (error) {
      throw _translate(error);
    }
  }

  @override
  void verifyVersion(ServerInfo info) {
    try {
      _client.verifyVersion(info);
    } on ProtocolVersionException catch (error) {
      throw VersionMismatchError(error.actual, error.supported);
    }
  }

  @override
  Future<String> health() async {
    try {
      return await _client.health();
    } on ApiException catch (error) {
      throw _translate(error);
    }
  }

  @override
  Stream<AgentEvent> events({int? since}) => _client.events(since: since);

  static ConnectionError _translate(ApiException error) {
    if (error.statusCode == 401 || error.statusCode == 403) {
      return const UnauthorizedError();
    }
    return ConnectionFailure(error.message);
  }
}

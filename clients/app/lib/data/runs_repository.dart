// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/run_info.dart';

/// The run operations the shell needs, expressed in [RunInfo] so presentation
/// code never imports `alteri_one_client`.
abstract interface class RunsRepository {
  /// Lists runs via `GET /v1/runs`.
  Future<List<RunInfo>> listRuns({String? state, int? limit});

  /// Starts a run with [profile] and [input] via `POST /v1/runs`.
  Future<String> createRun({required String profile, required String input});

  /// Returns the run [id] via `GET /v1/runs/{id}`.
  Future<RunInfo> getRun(String id);
}

/// A [RunsRepository] over the REST client.
@LazySingleton(as: RunsRepository)
final class ApiRunsRepository implements RunsRepository {
  new(this._client);

  final AlteriOneClient _client;

  @override
  Future<List<RunInfo>> listRuns({String? state, int? limit}) async {
    final List<RunView> runs = await _client.listRuns(
      state: state,
      limit: limit,
    );
    return runs.map(_map).toList();
  }

  @override
  Future<String> createRun({required String profile, required String input}) =>
      _client.createRun(profile: profile, input: input);

  @override
  Future<RunInfo> getRun(String id) async => _map(await _client.getRun(id));

  static RunInfo _map(RunView view) => RunInfo(
    id: view.id,
    profile: view.profile,
    state: view.state,
    steps: view.steps,
    result: view.result,
    changedFiles: view.changedFiles,
  );
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/checkpoint_info.dart';
import '../domain/run_action_error.dart';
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

  /// Pauses the run [id] via `POST /v1/runs/{id}:pause`.
  Future<RunInfo> pauseRun(String id);

  /// Resumes the run [id] via `POST /v1/runs/{id}:resume`.
  Future<RunInfo> resumeRun(String id);

  /// Cancels the run [id] via `POST /v1/runs/{id}:cancel`.
  Future<RunInfo> cancelRun(String id);

  /// Lists the checkpoints of run [id] via
  /// `GET /v1/runs/{id}/checkpoints`, oldest first.
  Future<List<CheckpointInfo>> getCheckpoints(String runId);

  /// Restores the checkpoint [checkpointId] of run [runId] via
  /// `POST /v1/runs/{runId}/checkpoints/{checkpointId}:restore`.
  Future<RunInfo> restoreCheckpoint(String runId, String checkpointId);
}

/// A [RunsRepository] over the REST client.
@LazySingleton(as: RunsRepository)
final class ApiRunsRepository implements RunsRepository {
  new(this._client);

  final AlteriOneClient _client;

  @override
  Future<List<RunInfo>> listRuns({String? state, int? limit}) =>
      _guard(() async {
        final List<RunView> runs = await _client.listRuns(
          state: state,
          limit: limit,
        );
        return runs.map(_map).toList();
      });

  @override
  Future<String> createRun({required String profile, required String input}) =>
      _guard(() => _client.createRun(profile: profile, input: input));

  @override
  Future<RunInfo> getRun(String id) =>
      _guard(() async => _map(await _client.getRun(id)));

  @override
  Future<RunInfo> pauseRun(String id) =>
      _guard(() async => _map(await _client.pauseRun(id)));

  @override
  Future<RunInfo> resumeRun(String id) =>
      _guard(() async => _map(await _client.resumeRun(id)));

  @override
  Future<RunInfo> cancelRun(String id) =>
      _guard(() async => _map(await _client.cancelRun(id)));

  @override
  Future<List<CheckpointInfo>> getCheckpoints(String runId) => _guard(
    () async =>
        (await _client.getCheckpoints(runId)).map(_mapCheckpoint).toList(),
  );

  @override
  Future<RunInfo> restoreCheckpoint(String runId, String checkpointId) =>
      _guard(
        () async => _map(await _client.restoreCheckpoint(runId, checkpointId)),
      );

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on ApiException catch (error) {
      throw _translate(error);
    } on Object {
      throw const RunActionFailure('the daemon is unreachable');
    }
  }

  static RunActionError _translate(ApiException error) =>
      switch (error.statusCode) {
        409 => const RunNotAllowedError(),
        404 => const RunNotFoundError(),
        >= 500 => const RunActionFailure(
          'the daemon could not complete the request',
        ),
        _ => RunActionFailure(error.message),
      };

  static CheckpointInfo _mapCheckpoint(CheckpointView view) => CheckpointInfo(
    id: view.cpId,
    transcriptSeq: view.transcriptSeq,
    at: view.at,
    files: view.files.map(_mapCheckpointFile).toList(),
  );

  static CheckpointFileInfo _mapCheckpointFile(CheckpointFileView view) =>
      CheckpointFileInfo(
        path: view.path,
        sha256: view.sha256,
        restorable: view.restorable,
        marker: view.marker,
      );

  static RunInfo _map(RunView view) => RunInfo(
    id: view.id,
    profile: view.profile,
    state: view.state,
    steps: view.steps,
    result: view.result,
    changedFiles: view.changedFiles,
  );
}

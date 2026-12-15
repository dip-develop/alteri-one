// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/approval_error.dart';
import '../domain/approval_info.dart';
import '../domain/read_only_notice.dart';

/// The approval operations the shell needs, expressed in [ApprovalInfo] so
/// presentation code never imports `alteri_one_client`.
abstract interface class ApprovalsRepository {
  /// Lists the approvals still waiting for a decision via `GET /v1/approvals`.
  Future<List<ApprovalInfo>> listApprovals();

  /// Records the owner's [approved] decision for approval [id] via
  /// `POST /v1/approvals/{id}`.
  Future<void> decideApproval(String id, bool approved);
}

/// An [ApprovalsRepository] over the REST client.
@LazySingleton(as: ApprovalsRepository)
final class ApiApprovalsRepository implements ApprovalsRepository {
  new(this._client);

  final AlteriOneClient _client;

  @override
  Future<List<ApprovalInfo>> listApprovals() => _guard(
    () async => (await _client.listApprovals()).map(_map).toList(),
    readOnlyMessage: readOnlyNotice,
  );

  @override
  Future<void> decideApproval(String id, bool approved) => _guard(() async {
    await _client.decideApproval(id, approved);
  }, readOnlyMessage: approvalApproveReadOnlyNotice);

  static Future<T> _guard<T>(
    Future<T> Function() call, {
    required String readOnlyMessage,
  }) async {
    try {
      return await call();
    } on ApiException catch (error) {
      throw _translate(error, readOnlyMessage);
    } on Object {
      throw const ApprovalFailure('the daemon is unreachable');
    }
  }

  static ApprovalError _translate(ApiException error, String readOnlyMessage) =>
      switch (error.statusCode) {
        401 || 403 => ApprovalReadOnlyError(readOnlyMessage),
        404 => const ApprovalNotFoundError(),
        409 => const ApprovalAlreadyDecidedError(),
        >= 500 => const ApprovalFailure(
          'the daemon could not complete the request',
        ),
        _ => ApprovalFailure(error.message),
      };

  static ApprovalInfo _map(ApprovalRequestView view) => ApprovalInfo(
    id: view.id,
    runId: view.runId,
    tool: view.tool,
    input: view.input,
    deadline: view.deadline,
  );
}

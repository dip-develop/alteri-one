// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/diagnostics_error.dart';
import '../domain/doctor_report.dart';

/// The diagnostics operations the shell needs, expressed in [DoctorReport] so
/// presentation code never imports `alteri_one_client`.
abstract interface class DoctorRepository {
  /// Reads the doctor report via `GET /v1/doctor`.
  Future<DoctorReport> getDoctorReport();
}

/// A [DoctorRepository] over the REST client.
@LazySingleton(as: DoctorRepository)
final class ApiDoctorRepository implements DoctorRepository {
  new(this._client);

  final AlteriOneClient _client;

  @override
  Future<DoctorReport> getDoctorReport() =>
      _guard(() async => _map(await _client.getDoctorReport()));

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on ApiException catch (error) {
      throw _translate(error);
    } on Object {
      throw const DiagnosticsFailure('the daemon is unreachable');
    }
  }

  static DiagnosticsError _translate(ApiException error) =>
      switch (error.statusCode) {
        401 || 403 => const DiagnosticsReadOnlyError(),
        >= 500 => const DiagnosticsFailure(
          'the daemon could not complete the request',
        ),
        _ => DiagnosticsFailure(error.message),
      };

  static DoctorReport _map(DoctorReportView view) => DoctorReport(
    checks: view.checks.map(_mapCheck).toList(growable: false),
    scopes: view.scopes,
  );

  static DoctorCheck _mapCheck(DoctorCheckView view) => DoctorCheck(
    name: view.name,
    status: _status(view.status),
    statusName: view.status,
    detail: view.detail,
  );

  static DoctorCheckStatus _status(String name) => switch (name) {
    'ok' => DoctorCheckStatus.ok,
    'warn' => DoctorCheckStatus.warn,
    'fail' => DoctorCheckStatus.fail,
    'skipped' => DoctorCheckStatus.skipped,
    _ => DoctorCheckStatus.unknown,
  };
}

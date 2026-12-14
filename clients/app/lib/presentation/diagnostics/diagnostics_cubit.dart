// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/doctor_repository.dart';
import '../../domain/diagnostics_error.dart';
import '../../domain/doctor_report.dart';

/// The state the doctor pane renders.
final class DiagnosticsSnapshot {
  const new({
    this.report,
    this.loading = false,
    this.loaded = false,
    this.error,
    this.readOnly = false,
  });

  /// The last report the daemon returned, or `null` before the first success.
  final DoctorReport? report;

  /// Whether a report request is in flight.
  final bool loading;

  /// Whether at least one report request has completed.
  final bool loaded;

  /// A report failure, cleared on the next successful load.
  final String? error;

  /// Whether the token lacks the `read` scope; the pane stays read-only
  /// instead of showing an error.
  final bool readOnly;

  /// Returns a copy with the given fields replaced.
  DiagnosticsSnapshot copyWith({
    DoctorReport? report,
    bool? loading,
    bool? loaded,
    Object? error = _unset,
    bool? readOnly,
  }) => DiagnosticsSnapshot(
    report: report ?? this.report,
    loading: loading ?? this.loading,
    loaded: loaded ?? this.loaded,
    error: identical(error, _unset) ? this.error : error as String?,
    readOnly: readOnly ?? this.readOnly,
  );

  static const Object _unset = Object();
}

/// Loads `GET /v1/doctor` and keeps the last report.
///
/// The report is fetched over REST only; there is no live topic for it, so the
/// pane reloads on open and when the owner presses Refresh.
@lazySingleton
final class DiagnosticsCubit extends Cubit<DiagnosticsSnapshot> {
  /// Creates the cubit over [repository].
  new(this._repository) : super(const DiagnosticsSnapshot());

  final DoctorRepository _repository;

  static const String _fallbackError = 'the daemon is unreachable';

  /// Loads the doctor report; Refresh calls it again.
  Future<void> load() async {
    if (state.loading) return;
    emit(state.copyWith(loading: true, error: null, readOnly: false));
    try {
      final DoctorReport report = await _repository.getDoctorReport();
      emit(
        state.copyWith(
          report: report,
          loading: false,
          loaded: true,
          error: null,
          readOnly: false,
        ),
      );
    } on DiagnosticsReadOnlyError {
      emit(
        state.copyWith(
          loading: false,
          loaded: true,
          readOnly: true,
          error: null,
        ),
      );
    } on DiagnosticsError catch (error) {
      emit(state.copyWith(loading: false, loaded: true, error: error.message));
    } on Object {
      emit(state.copyWith(loading: false, loaded: true, error: _fallbackError));
    }
  }
}

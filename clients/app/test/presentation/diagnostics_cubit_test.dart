// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/doctor_repository.dart';
import 'package:alteri_one_app/domain/diagnostics_error.dart';
import 'package:alteri_one_app/domain/doctor_report.dart';
import 'package:alteri_one_app/presentation/diagnostics/diagnostics_cubit.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockDoctorRepository extends Mock implements DoctorRepository {}

void main() {
  const DoctorReport report = DoctorReport(
    checks: <DoctorCheck>[
      DoctorCheck(
        name: 'llama_tools',
        status: DoctorCheckStatus.fail,
        statusName: 'fail',
        detail: 'tools exposed',
      ),
    ],
    scopes: <String>['read'],
  );

  late _MockDoctorRepository repository;

  setUp(() => repository = _MockDoctorRepository());

  blocTest<DiagnosticsCubit, DiagnosticsSnapshot>(
    'load emits the report after a loading state',
    build: () {
      when(() => repository.getDoctorReport()).thenAnswer((_) async => report);
      return DiagnosticsCubit(repository);
    },
    act: (DiagnosticsCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<DiagnosticsSnapshot>().having(
        (DiagnosticsSnapshot state) => state.loading,
        'loading',
        isTrue,
      ),
      isA<DiagnosticsSnapshot>()
          .having((DiagnosticsSnapshot state) => state.report, 'report', report)
          .having((DiagnosticsSnapshot state) => state.loaded, 'loaded', isTrue)
          .having((DiagnosticsSnapshot state) => state.error, 'error', isNull),
    ],
  );

  blocTest<DiagnosticsCubit, DiagnosticsSnapshot>(
    'a failure keeps the translated message and no report',
    build: () {
      when(() => repository.getDoctorReport())
          .thenThrow(const DiagnosticsFailure('the daemon said no'));
      return DiagnosticsCubit(repository);
    },
    act: (DiagnosticsCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<DiagnosticsSnapshot>(),
      isA<DiagnosticsSnapshot>()
          .having(
            (DiagnosticsSnapshot state) => state.error,
            'error',
            'the daemon said no',
          )
          .having(
            (DiagnosticsSnapshot state) => state.report,
            'report',
            isNull,
          ),
    ],
  );

  blocTest<DiagnosticsCubit, DiagnosticsSnapshot>(
    'a 403 sets the read-only flag instead of an error',
    build: () {
      when(() => repository.getDoctorReport())
          .thenThrow(const DiagnosticsReadOnlyError());
      return DiagnosticsCubit(repository);
    },
    act: (DiagnosticsCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<DiagnosticsSnapshot>(),
      isA<DiagnosticsSnapshot>()
          .having(
            (DiagnosticsSnapshot state) => state.readOnly,
            'readOnly',
            isTrue,
          )
          .having((DiagnosticsSnapshot state) => state.error, 'error', isNull),
    ],
  );
}

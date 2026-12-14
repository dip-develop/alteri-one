// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/doctor_repository.dart';
import 'package:alteri_one_app/data/extensions_repository.dart';
import 'package:alteri_one_app/data/triggers_repository.dart';
import 'package:alteri_one_app/domain/doctor_report.dart';
import 'package:alteri_one_app/domain/extension_info.dart';
import 'package:alteri_one_app/domain/trigger_info.dart';
import 'package:alteri_one_app/presentation/diagnostics/diagnostics_cubit.dart';
import 'package:alteri_one_app/presentation/diagnostics/diagnostics_screen.dart';
import 'package:alteri_one_app/presentation/extensions/extensions_cubit.dart';
import 'package:alteri_one_app/presentation/theme/app_theme.dart';
import 'package:alteri_one_app/presentation/triggers/triggers_cubit.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _EmptyExtensionsRepository implements ExtensionsRepository {
  @override
  Future<List<ExtensionInfo>> listExtensions() async => <ExtensionInfo>[];
}

final class _EmptyTriggersRepository implements TriggersRepository {
  @override
  Future<List<TriggerInfo>> listTriggers() async => <TriggerInfo>[];

  @override
  Future<TriggerInfo> setEnabled(String id, bool enabled) async =>
      throw UnimplementedError();
}

final class _FailingDoctorRepository implements DoctorRepository {
  @override
  Future<DoctorReport> getDoctorReport() async => const DoctorReport(
    checks: <DoctorCheck>[
      DoctorCheck(
        name: 'llama_tools',
        status: DoctorCheckStatus.ok,
        statusName: 'ok',
        detail: 'no built-in tools exposed',
      ),
      DoctorCheck(
        name: 'providers',
        status: DoctorCheckStatus.fail,
        statusName: 'fail',
        detail: 'the provider rejected the token',
      ),
    ],
    scopes: <String>['read', 'run'],
  );
}

void main() {
  testWidgets('the doctor pane renders a failing check as an error row', (
    WidgetTester tester,
  ) async {
    final ExtensionsCubit extensions = ExtensionsCubit(
      _EmptyExtensionsRepository(),
    );
    final TriggersCubit triggers = TriggersCubit(_EmptyTriggersRepository());
    final DiagnosticsCubit diagnostics = DiagnosticsCubit(
      _FailingDoctorRepository(),
    );
    addTearDown(extensions.close);
    addTearDown(triggers.close);
    addTearDown(diagnostics.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: MultiBlocProvider(
            providers: <BlocProvider<dynamic>>[
              BlocProvider<ExtensionsCubit>.value(value: extensions),
              BlocProvider<TriggersCubit>.value(value: triggers),
              BlocProvider<DiagnosticsCubit>.value(value: diagnostics),
            ],
            child: const DiagnosticsScreen(),
          ),
        ),
      ),
    );
    for (int i = 0; i < 4; i++) {
      await tester.pump();
    }

    expect(find.text('Diagnostics'), findsOneWidget);
    expect(find.text('ok'), findsOneWidget);
    expect(find.text('fail'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.text('the provider rejected the token'), findsOneWidget);
    expect(find.text('Scopes: read, run'), findsOneWidget);
    expect(find.text('No extensions.'), findsOneWidget);
    expect(find.text('No triggers.'), findsOneWidget);
  });
}

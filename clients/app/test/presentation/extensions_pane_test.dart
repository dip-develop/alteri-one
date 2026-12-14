// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/extensions_repository.dart';
import 'package:alteri_one_app/domain/extension_info.dart';
import 'package:alteri_one_app/presentation/extensions/extensions_cubit.dart';
import 'package:alteri_one_app/presentation/extensions/extensions_pane.dart';
import 'package:alteri_one_app/presentation/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _FakeExtensionsRepository implements ExtensionsRepository {
  new(this.extensions);

  final List<ExtensionInfo> extensions;

  @override
  Future<List<ExtensionInfo>> listExtensions() async => extensions;
}

Widget _pumpPane(ExtensionsCubit cubit) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(
    body: BlocProvider<ExtensionsCubit>.value(
      value: cubit,
      child: const ExtensionsPane(),
    ),
  ),
);

void main() {
  testWidgets('an empty list shows the empty state, not a spinner', (
    WidgetTester tester,
  ) async {
    final ExtensionsCubit cubit = ExtensionsCubit(
      _FakeExtensionsRepository(const <ExtensionInfo>[]),
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(_pumpPane(cubit));
    await cubit.load();
    await tester.pump();

    expect(find.text('No extensions.'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('the lifecycle states render and crashed is an error row', (
    WidgetTester tester,
  ) async {
    final ExtensionsCubit cubit = ExtensionsCubit(
      _FakeExtensionsRepository(const <ExtensionInfo>[
        ExtensionInfo(
          id: 'weather',
          state: ExtensionState.loaded,
          stateName: 'loaded',
        ),
        ExtensionInfo(
          id: 'broken',
          state: ExtensionState.crashed,
          stateName: 'crashed',
        ),
      ]),
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(_pumpPane(cubit));
    await cubit.load();
    await tester.pump();

    expect(find.text('weather'), findsOneWidget);
    expect(find.text('loaded'), findsOneWidget);
    expect(find.text('broken'), findsOneWidget);
    expect(find.text('crashed'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });
}

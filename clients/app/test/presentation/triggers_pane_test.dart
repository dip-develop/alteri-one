// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/triggers_repository.dart';
import 'package:alteri_one_app/domain/read_only_notice.dart';
import 'package:alteri_one_app/domain/trigger_error.dart';
import 'package:alteri_one_app/domain/trigger_info.dart';
import 'package:alteri_one_app/presentation/theme/app_theme.dart';
import 'package:alteri_one_app/presentation/triggers/triggers_cubit.dart';
import 'package:alteri_one_app/presentation/triggers/triggers_pane.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const TriggerInfo _trigger = TriggerInfo(
  id: 'nightly',
  profile: 'assistant',
  enabled: true,
);

final class _ReadOnlyTriggersRepository implements TriggersRepository {
  @override
  Future<List<TriggerInfo>> listTriggers() async => <TriggerInfo>[_trigger];

  @override
  Future<TriggerInfo> setEnabled(String id, bool enabled) async =>
      throw const TriggerReadOnlyError(triggerAdminReadOnlyNotice);
}

final class _ReadOnlyListTriggersRepository implements TriggersRepository {
  @override
  Future<List<TriggerInfo>> listTriggers() async =>
      throw const TriggerReadOnlyError();

  @override
  Future<TriggerInfo> setEnabled(String id, bool enabled) async =>
      throw const TriggerReadOnlyError(triggerAdminReadOnlyNotice);
}

Widget _pumpPane(TriggersCubit cubit) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(
    body: BlocProvider<TriggersCubit>.value(
      value: cubit,
      child: const TriggersPane(),
    ),
  ),
);

void main() {
  testWidgets('a 403 on a toggle shows the read-only notice, not a dialog', (
    WidgetTester tester,
  ) async {
    final TriggersCubit cubit = TriggersCubit(_ReadOnlyTriggersRepository());
    addTearDown(cubit.close);

    await tester.pumpWidget(_pumpPane(cubit));
    await cubit.load();
    await tester.pump();

    expect(find.text('nightly'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNotNull);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('read-only'), findsOneWidget);
    expect(find.textContaining('needs admin'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
  });

  testWidgets('a 403 on the list shows the generic notice, not admin', (
    WidgetTester tester,
  ) async {
    final TriggersCubit cubit = TriggersCubit(
      _ReadOnlyListTriggersRepository(),
    );
    addTearDown(cubit.close);

    await tester.pumpWidget(_pumpPane(cubit));
    await cubit.load();
    await tester.pump();

    expect(find.text(readOnlyNotice), findsOneWidget);
    expect(find.textContaining('admin'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });
}

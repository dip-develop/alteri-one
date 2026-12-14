// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/triggers_repository.dart';
import 'package:alteri_one_app/domain/read_only_notice.dart';
import 'package:alteri_one_app/domain/trigger_error.dart';
import 'package:alteri_one_app/domain/trigger_info.dart';
import 'package:alteri_one_app/presentation/triggers/triggers_cubit.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockTriggersRepository extends Mock
    implements TriggersRepository {}

void main() {
  const TriggerInfo enabled = TriggerInfo(
    id: 'nightly',
    profile: 'assistant',
    enabled: true,
  );
  const TriggerInfo disabled = TriggerInfo(
    id: 'nightly',
    profile: 'assistant',
    enabled: false,
  );

  late _MockTriggersRepository repository;

  setUp(() => repository = _MockTriggersRepository());

  blocTest<TriggersCubit, TriggersSnapshot>(
    'load emits the list after a loading state',
    build: () {
      when(() => repository.listTriggers())
          .thenAnswer((_) async => <TriggerInfo>[enabled]);
      return TriggersCubit(repository);
    },
    act: (TriggersCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<TriggersSnapshot>().having(
        (TriggersSnapshot state) => state.loading,
        'loading',
        isTrue,
      ),
      isA<TriggersSnapshot>()
          .having((TriggersSnapshot state) => state.loading, 'loading', isFalse)
          .having((TriggersSnapshot state) => state.loaded, 'loaded', isTrue)
          .having(
            (TriggersSnapshot state) => state.triggers,
            'triggers',
            <TriggerInfo>[enabled],
          ),
    ],
  );

  test('a successful toggle refetches the list', () async {
    when(() => repository.listTriggers())
        .thenAnswer((_) async => <TriggerInfo>[enabled]);
    when(() => repository.setEnabled('nightly', false))
        .thenAnswer((_) async => disabled);
    final TriggersCubit cubit = TriggersCubit(repository);
    addTearDown(cubit.close);
    await cubit.load();
    when(() => repository.listTriggers())
        .thenAnswer((_) async => <TriggerInfo>[disabled]);

    await cubit.setEnabled('nightly', false);

    verify(() => repository.setEnabled('nightly', false)).called(1);
    verify(() => repository.listTriggers()).called(2);
    expect(cubit.state.pendingId, isNull);
    expect(cubit.state.triggers.single.enabled, isFalse);
  });

  test('a 403 leaves the pane read-only and does not refetch', () async {
    when(() => repository.listTriggers())
        .thenAnswer((_) async => <TriggerInfo>[enabled]);
    when(() => repository.setEnabled('nightly', false))
        .thenThrow(const TriggerReadOnlyError(triggerAdminReadOnlyNotice));
    final TriggersCubit cubit = TriggersCubit(repository);
    addTearDown(cubit.close);
    await cubit.load();

    await cubit.setEnabled('nightly', false);

    expect(cubit.state.readOnly, isTrue);
    expect(cubit.state.error, isNull);
    expect(cubit.state.pendingId, isNull);
    verify(() => repository.listTriggers()).called(1);
  });

  test('a toggle failure keeps the translated message', () async {
    when(() => repository.listTriggers())
        .thenAnswer((_) async => <TriggerInfo>[enabled]);
    when(() => repository.setEnabled('nightly', false))
        .thenThrow(const TriggerFailure('the daemon said no'));
    final TriggersCubit cubit = TriggersCubit(repository);
    addTearDown(cubit.close);
    await cubit.load();

    await cubit.setEnabled('nightly', false);

    expect(cubit.state.error, 'the daemon said no');
    expect(cubit.state.pendingId, isNull);
    expect(cubit.state.readOnly, isFalse);
  });

  blocTest<TriggersCubit, TriggersSnapshot>(
    'a 403 on the list sets the read-only flag',
    build: () {
      when(() => repository.listTriggers())
          .thenThrow(const TriggerReadOnlyError());
      return TriggersCubit(repository);
    },
    act: (TriggersCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<TriggersSnapshot>(),
      isA<TriggersSnapshot>().having(
        (TriggersSnapshot state) => state.readOnly,
        'readOnly',
        isTrue,
      ),
    ],
  );

  test('a successful load clears read-only from an earlier 403', () async {
    when(() => repository.listTriggers())
        .thenThrow(const TriggerReadOnlyError());
    final TriggersCubit cubit = TriggersCubit(repository);
    addTearDown(cubit.close);
    await cubit.load();

    expect(cubit.state.readOnly, isTrue);
    expect(cubit.state.readOnlyMessage, readOnlyNotice);

    when(() => repository.listTriggers())
        .thenAnswer((_) async => <TriggerInfo>[enabled]);
    await cubit.load();

    // readOnly false is what re-enables the switches in the pane.
    expect(cubit.state.readOnly, isFalse);
    expect(cubit.state.readOnlyMessage, isNull);
    expect(cubit.state.triggers, <TriggerInfo>[enabled]);

    when(() => repository.setEnabled('nightly', false))
        .thenThrow(const TriggerReadOnlyError(triggerAdminReadOnlyNotice));
    await cubit.setEnabled('nightly', false);

    expect(cubit.state.readOnly, isTrue);
    expect(cubit.state.readOnlyMessage, triggerAdminReadOnlyNotice);
    expect(cubit.state.error, isNull);
  });
}

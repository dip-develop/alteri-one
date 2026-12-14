// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/extensions_repository.dart';
import 'package:alteri_one_app/domain/extension_info.dart';
import 'package:alteri_one_app/domain/extensions_error.dart';
import 'package:alteri_one_app/presentation/extensions/extensions_cubit.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockExtensionsRepository extends Mock
    implements ExtensionsRepository {}

void main() {
  const ExtensionInfo loaded = ExtensionInfo(
    id: 'weather',
    state: ExtensionState.loaded,
    stateName: 'loaded',
  );

  late _MockExtensionsRepository repository;

  setUp(() => repository = _MockExtensionsRepository());

  blocTest<ExtensionsCubit, ExtensionsSnapshot>(
    'load emits a loading state and then the list',
    build: () {
      when(() => repository.listExtensions())
          .thenAnswer((_) async => <ExtensionInfo>[loaded]);
      return ExtensionsCubit(repository);
    },
    act: (ExtensionsCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<ExtensionsSnapshot>().having(
        (ExtensionsSnapshot state) => state.loading,
        'loading',
        isTrue,
      ),
      isA<ExtensionsSnapshot>()
          .having(
            (ExtensionsSnapshot state) => state.loading,
            'loading',
            isFalse,
          )
          .having((ExtensionsSnapshot state) => state.loaded, 'loaded', isTrue)
          .having(
            (ExtensionsSnapshot state) => state.extensions,
            'extensions',
            <ExtensionInfo>[loaded],
          )
          .having((ExtensionsSnapshot state) => state.error, 'error', isNull),
    ],
  );

  blocTest<ExtensionsCubit, ExtensionsSnapshot>(
    'a failure keeps the translated message and no list',
    build: () {
      when(() => repository.listExtensions())
          .thenThrow(const ExtensionsFailure('the daemon said no'));
      return ExtensionsCubit(repository);
    },
    act: (ExtensionsCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<ExtensionsSnapshot>().having(
        (ExtensionsSnapshot state) => state.loading,
        'loading',
        isTrue,
      ),
      isA<ExtensionsSnapshot>()
          .having(
            (ExtensionsSnapshot state) => state.loading,
            'loading',
            isFalse,
          )
          .having(
            (ExtensionsSnapshot state) => state.error,
            'error',
            'the daemon said no',
          ),
    ],
  );

  blocTest<ExtensionsCubit, ExtensionsSnapshot>(
    'a 403 sets the read-only flag instead of an error',
    build: () {
      when(() => repository.listExtensions())
          .thenThrow(const ExtensionsReadOnlyError());
      return ExtensionsCubit(repository);
    },
    act: (ExtensionsCubit cubit) => cubit.load(),
    expect: () => <Matcher>[
      isA<ExtensionsSnapshot>(),
      isA<ExtensionsSnapshot>()
          .having(
            (ExtensionsSnapshot state) => state.readOnly,
            'readOnly',
            isTrue,
          )
          .having((ExtensionsSnapshot state) => state.error, 'error', isNull),
    ],
  );

  test('load can be repeated for a manual refresh', () async {
    var calls = 0;
    when(() => repository.listExtensions()).thenAnswer((_) async {
      calls++;
      return calls == 1
          ? <ExtensionInfo>[loaded]
          : <ExtensionInfo>[loaded, loaded];
    });
    final ExtensionsCubit cubit = ExtensionsCubit(repository);
    addTearDown(cubit.close);

    await cubit.load();
    expect(cubit.state.extensions, <ExtensionInfo>[loaded]);

    await cubit.load();
    expect(cubit.state.extensions, hasLength(2));
    verify(() => repository.listExtensions()).called(2);
  });

  test('an empty list is a loaded empty state', () async {
    when(() => repository.listExtensions())
        .thenAnswer((_) async => <ExtensionInfo>[]);
    final ExtensionsCubit cubit = ExtensionsCubit(repository);
    addTearDown(cubit.close);

    await cubit.load();

    expect(cubit.state.loaded, isTrue);
    expect(cubit.state.extensions, isEmpty);
    expect(cubit.state.error, isNull);
  });
}

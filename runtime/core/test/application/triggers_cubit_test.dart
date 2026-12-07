// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Loop protection in [TriggersCubit]: chain depth limit, per-trigger rate
/// limit, and `depth + 1` on a run-produced event
/// (docs/spec/domain.md, section 8.7; docs/plan/M9.md Step 4).
library;

import 'dart:async';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// A [TriggerRunStarterPort] that records each start.
final class _RecordingStarter implements TriggerRunStarterPort {
  final List<({String triggerId, String profile, String input, RunMode mode})>
  starts = [];

  @override
  Future<void> start({
    required String triggerId,
    required String profile,
    required String input,
    required RunMode mode,
  }) async {
    starts.add((
      triggerId: triggerId,
      profile: profile,
      input: input,
      mode: mode,
    ));
  }
}

TriggerSpec _spec(
  String id, {
  int? maxPerHour,
  RunMode mode = RunMode.resident,
  bool enabled = true,
}) => TriggerSpec(
  id: id,
  profile: 'assistant',
  cron: '0 9 * * *',
  maxPerHour: maxPerHour,
  enabled: enabled,
  mode: mode,
);

/// A [TriggerRejectionStorePort] backed by an in-memory list.
final class _RecordingRejectionStore implements TriggerRejectionStorePort {
  new({List<TriggerRejection> seed = const []}) : seeded = [...seed];

  final List<TriggerRejection> seeded;
  final List<TriggerRejection> appended = [];

  /// When set, [append] fails the way an unavailable box would.
  bool failAppend = false;

  /// When set, [recent] fails the way an unavailable box would.
  bool failRecent = false;

  /// When set, [recent] waits for it, simulating a slow startup read.
  Completer<List<TriggerRejection>>? recentGate;

  @override
  Future<void> append(TriggerRejection rejection) async {
    if (failAppend) throw StateError('store unavailable');
    appended.add(rejection);
  }

  @override
  Future<List<TriggerRejection>> recent({
    int limit = TriggerRejectionStorePort.retention,
  }) async {
    if (failRecent) throw StateError('store unavailable');
    final gate = recentGate;
    if (gate != null) return await gate.future;
    final all = [...seeded, ...appended];
    final start = all.length > limit ? all.length - limit : 0;
    return all.sublist(start);
  }

  @override
  Future<List<TriggerRejection>> forTrigger(
    String id, {
    int limit = TriggerRejectionStorePort.retention,
  }) async {
    final all = await recent(limit: limit);
    return all.where((r) => r.triggerId == id).toList();
  }
}

void main() {
  setUp(applyBlocDefaults);

  // A fixed clock: 2026-03-10 10:15.
  final now = DateTime(2026, 3, 10, 10, 15);

  group('TriggersCubit loop protection', () {
    test(
      'an event at the depth limit is rejected and recorded, no run',
      () async {
        final starter = _RecordingStarter();
        final cubit = TriggersCubit(starter: starter)..useClock(() => now);
        await cubit.useTriggers([_spec('daily')]);
        addTearDown(cubit.close);

        final atDepth = TriggerEvent('chain-1', TriggerEvent.defaultMaxDepth);
        final next = await cubit.handle(
          atDepth,
          triggerId: 'daily',
          profile: 'assistant',
          input: 'go',
        );

        expect(next, isNull);
        expect(starter.starts, isEmpty);
        expect(cubit.state.rejections, hasLength(1));
        final rejection = cubit.state.rejections.single;
        expect(rejection.triggerId, 'daily');
        expect(rejection.chainId, 'chain-1');
        expect(rejection.depth, TriggerEvent.defaultMaxDepth);
        expect(rejection.reason, TriggerRejectionReason.depthExceeded);
        expect(rejection.at, now);
      },
    );

    test('an event under the depth limit starts a run', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      await cubit.useTriggers([_spec('daily')]);
      addTearDown(cubit.close);

      final event = TriggerEvent('chain-1', 1);
      final next = await cubit.handle(
        event,
        triggerId: 'daily',
        profile: 'assistant',
        input: 'go',
      );

      expect(starter.starts, hasLength(1));
      expect(starter.starts.single.profile, 'assistant');
      expect(starter.starts.single.mode, RunMode.resident);
      expect(cubit.state.rejections, isEmpty);
      // The run-produced event is depth + 1 in the same chain.
      expect(next, isNotNull);
      expect(next!.depth, 2);
      expect(next.chainId, 'chain-1');
    });

    test(
      'a run-produced event keeps the chainId and increments depth',
      () async {
        final starter = _RecordingStarter();
        final cubit = TriggersCubit(starter: starter)..useClock(() => now);
        await cubit.useTriggers([_spec('daily')]);
        addTearDown(cubit.close);

        final original = TriggerEvent('chain-9', 0);
        final produced = await cubit.handle(
          original,
          triggerId: 'daily',
          profile: 'assistant',
          input: 'go',
        );

        expect(produced, isNotNull);
        expect(produced!.chainId, original.chainId);
        expect(produced.depth, original.depth + 1);
      },
    );

    test('the rate limit drops the excess beyond max_per_hour', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      await cubit.useTriggers([_spec('chatty', maxPerHour: 2)]);
      addTearDown(cubit.close);

      // Three events within the same hour; only two may start a run.
      for (var i = 0; i < 3; i++) {
        await cubit.handle(
          TriggerEvent('chain-$i', 0),
          triggerId: 'chatty',
          profile: 'assistant',
          input: 'go',
        );
      }

      expect(starter.starts, hasLength(2));
      expect(cubit.state.rejections, hasLength(1));
      final rejection = cubit.state.rejections.single;
      expect(rejection.triggerId, 'chatty');
      expect(rejection.reason, TriggerRejectionReason.rateLimited);
    });

    test(
      'a fire outside the hour window does not count against the limit',
      () async {
        final starter = _RecordingStarter();
        var clockNow = now;
        final cubit = TriggersCubit(starter: starter)..useClock(() => clockNow);
        await cubit.useTriggers([_spec('chatty', maxPerHour: 1)]);
        addTearDown(cubit.close);

        await cubit.handle(
          TriggerEvent('chain-0', 0),
          triggerId: 'chatty',
          profile: 'assistant',
          input: 'go',
        );
        // Still within the hour: the second is dropped.
        await cubit.handle(
          TriggerEvent('chain-1', 0),
          triggerId: 'chatty',
          profile: 'assistant',
          input: 'go',
        );
        expect(starter.starts, hasLength(1));
        expect(cubit.state.rejections, hasLength(1));

        // An hour later the window has slid: a new fire is admitted.
        clockNow = now.add(const Duration(hours: 1, seconds: 1));
        await cubit.handle(
          TriggerEvent('chain-2', 0),
          triggerId: 'chatty',
          profile: 'assistant',
          input: 'go',
        );
        expect(starter.starts, hasLength(2));
        expect(cubit.state.rejections, hasLength(1));
      },
    );

    test(
      'a not-rate-limited, under-depth event starts a run normally',
      () async {
        final starter = _RecordingStarter();
        final cubit = TriggersCubit(starter: starter)..useClock(() => now);
        await cubit.useTriggers([_spec('daily')]);
        addTearDown(cubit.close);

        final next = await cubit.handle(
          TriggerEvent('chain-1', 0),
          triggerId: 'daily',
          profile: 'assistant',
          input: 'go',
        );

        expect(starter.starts, hasLength(1));
        expect(next, isNotNull);
        expect(cubit.state.rejections, isEmpty);
      },
    );

    test(
      'an unknown trigger (no spec) is admitted as resident with no rate limit',
      () async {
        final starter = _RecordingStarter();
        final cubit = TriggersCubit(starter: starter)..useClock(() => now);
        addTearDown(cubit.close);

        final next = await cubit.handle(
          TriggerEvent('chain-1', 0),
          triggerId: 'ghost',
          profile: 'assistant',
          input: 'go',
        );

        expect(starter.starts, hasLength(1));
        expect(starter.starts.single.mode, RunMode.resident);
        expect(next, isNotNull);
        expect(cubit.state.rejections, isEmpty);
      },
    );

    test('two triggers keep independent rate windows', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      await cubit.useTriggers([
        _spec('a', maxPerHour: 1),
        _spec('b', maxPerHour: 1),
      ]);
      addTearDown(cubit.close);

      // Firing `a` must not consume `b`'s budget.
      await cubit.handle(
        TriggerEvent('chain-a', 0),
        triggerId: 'a',
        profile: 'assistant',
        input: 'go',
      );
      await cubit.handle(
        TriggerEvent('chain-b', 0),
        triggerId: 'b',
        profile: 'assistant',
        input: 'go',
      );
      expect(starter.starts, hasLength(2));

      // `a` is now over its own limit; `b` is untouched.
      await cubit.handle(
        TriggerEvent('chain-a2', 0),
        triggerId: 'a',
        profile: 'assistant',
        input: 'go',
      );
      expect(starter.starts, hasLength(2));
      expect(cubit.state.rejections, hasLength(1));
      expect(cubit.state.rejections.single.triggerId, 'a');
      expect(
        cubit.state.rejections.single.reason,
        TriggerRejectionReason.rateLimited,
      );
    });

    test(
      'a fire exactly one hour later is admitted (isAfter is strict)',
      () async {
        final starter = _RecordingStarter();
        var clockNow = now;
        final cubit = TriggersCubit(starter: starter)..useClock(() => clockNow);
        await cubit.useTriggers([_spec('chatty', maxPerHour: 1)]);
        addTearDown(cubit.close);

        await cubit.handle(
          TriggerEvent('chain-0', 0),
          triggerId: 'chatty',
          profile: 'assistant',
          input: 'go',
        );
        // Exactly one hour later: windowStart == the first fire, and
        // `isAfter` is strict, so the first fire has left the window.
        clockNow = now.add(const Duration(hours: 1));
        await cubit.handle(
          TriggerEvent('chain-1', 0),
          triggerId: 'chatty',
          profile: 'assistant',
          input: 'go',
        );

        expect(starter.starts, hasLength(2));
        expect(cubit.state.rejections, isEmpty);
      },
    );

    test('max_per_hour of 0 rejects every fire as rate limited', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      await cubit.useTriggers([_spec('never', maxPerHour: 0)]);
      addTearDown(cubit.close);

      await cubit.handle(
        TriggerEvent('chain-0', 0),
        triggerId: 'never',
        profile: 'assistant',
        input: 'go',
      );
      await cubit.handle(
        TriggerEvent('chain-1', 0),
        triggerId: 'never',
        profile: 'assistant',
        input: 'go',
      );

      expect(starter.starts, isEmpty);
      expect(cubit.state.rejections, hasLength(2));
      expect(
        cubit.state.rejections.every(
          (r) => r.reason == TriggerRejectionReason.rateLimited,
        ),
        isTrue,
      );
    });

    test('a disabled trigger is rejected with reason disabled', () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useClock(() => now);
      await cubit.useTriggers([_spec('off')]);
      cubit.register('off');
      addTearDown(cubit.close);

      final next = await cubit.handle(
        TriggerEvent('chain-1', 0),
        triggerId: 'off',
        profile: 'assistant',
        input: 'go',
      );

      expect(next, isNull);
      expect(starter.starts, isEmpty);
      expect(cubit.state.rejections, hasLength(1));
      expect(
        cubit.state.rejections.single.reason,
        TriggerRejectionReason.disabled,
      );
    });

    test('a rejection is persisted through the port', () async {
      final starter = _RecordingStarter();
      final store = _RecordingRejectionStore();
      final cubit = TriggersCubit(starter: starter)
        ..useClock(() => now)
        ..useRejectionStore(store);
      await cubit.useTriggers([_spec('daily')]);
      addTearDown(cubit.close);

      final next = await cubit.handle(
        TriggerEvent('chain-1', TriggerEvent.defaultMaxDepth),
        triggerId: 'daily',
        profile: 'assistant',
        input: 'go',
      );

      expect(next, isNull);
      expect(starter.starts, isEmpty);
      expect(store.appended, hasLength(1));
      final stored = store.appended.single;
      expect(stored.triggerId, 'daily');
      expect(stored.chainId, 'chain-1');
      expect(stored.depth, TriggerEvent.defaultMaxDepth);
      expect(stored.reason, TriggerRejectionReason.depthExceeded);
      expect(stored.at, now);
      // The observable log and the persisted record agree.
      expect(cubit.state.rejections, [stored]);
    });

    test('a failing store still rejects without throwing', () async {
      final starter = _RecordingStarter();
      final store = _RecordingRejectionStore()..failAppend = true;
      final cubit = TriggersCubit(starter: starter)
        ..useClock(() => now)
        ..useRejectionStore(store);
      await cubit.useTriggers([_spec('daily')]);
      addTearDown(cubit.close);

      final next = await cubit.handle(
        TriggerEvent('chain-1', TriggerEvent.defaultMaxDepth),
        triggerId: 'daily',
        profile: 'assistant',
        input: 'go',
      );

      expect(next, isNull);
      expect(starter.starts, isEmpty);
      expect(store.appended, isEmpty);
      expect(cubit.state.rejections, hasLength(1));
    });

    test('the rejection log is seeded on startup', () async {
      final seeded = [
        TriggerRejection(
          'daily',
          'chain-0',
          0,
          TriggerRejectionReason.rateLimited,
          now.subtract(const Duration(minutes: 2)),
        ),
        TriggerRejection(
          'daily',
          'chain-1',
          3,
          TriggerRejectionReason.depthExceeded,
          now.subtract(const Duration(minutes: 1)),
        ),
      ];
      final store = _RecordingRejectionStore(seed: seeded);
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)..useRejectionStore(store);

      await cubit.useTriggers([_spec('daily')]);
      addTearDown(cubit.close);

      expect(cubit.state.rejections, seeded);
    });

    test(
      'a rejection arriving while the seed is pending survives it',
      () async {
        final seeded = TriggerRejection(
          'daily',
          'chain-old',
          0,
          TriggerRejectionReason.rateLimited,
          now.subtract(const Duration(minutes: 1)),
        );
        final store = _RecordingRejectionStore(seed: [seeded])
          ..recentGate = Completer<List<TriggerRejection>>();
        final starter = _RecordingStarter();
        final cubit = TriggersCubit(starter: starter)
          ..useClock(() => now)
          ..useRejectionStore(store);
        addTearDown(cubit.close);

        final seedFuture = cubit.useTriggers([_spec('daily')]);
        // A rejection arrives before the seed read completes.
        final next = await cubit.handle(
          TriggerEvent('chain-new', TriggerEvent.defaultMaxDepth),
          triggerId: 'daily',
          profile: 'assistant',
          input: 'go',
        );
        store.recentGate!.complete([seeded]);
        await seedFuture;

        expect(next, isNull);
        expect(cubit.state.rejections, hasLength(2));
        expect(cubit.state.rejections.first, seeded);
        expect(cubit.state.rejections.last.chainId, 'chain-new');
      },
    );

    test(
      'the seed merge does not duplicate a record already in memory',
      () async {
        final seededRecord = TriggerRejection(
          'daily',
          'chain-seeded',
          0,
          TriggerRejectionReason.rateLimited,
          now.subtract(const Duration(minutes: 1)),
        );
        final store = _RecordingRejectionStore()
          ..recentGate = Completer<List<TriggerRejection>>();
        final starter = _RecordingStarter();
        final cubit = TriggersCubit(starter: starter)
          ..useClock(() => now)
          ..useRejectionStore(store);
        addTearDown(cubit.close);

        final seedFuture = cubit.useTriggers([_spec('daily')]);
        await cubit.handle(
          TriggerEvent('chain-new', TriggerEvent.defaultMaxDepth),
          triggerId: 'daily',
          profile: 'assistant',
          input: 'go',
        );
        final arrived = cubit.state.rejections.single;
        // The snapshot includes the record that also arrived in memory, the way
        // a store read racing the append can see it.
        store.recentGate!.complete([arrived, seededRecord]);
        await seedFuture;

        expect(cubit.state.rejections, hasLength(2));
        expect(cubit.state.rejections, [arrived, seededRecord]);
      },
    );

    test(
      'a throwing recent at startup is swallowed and leaves the log usable',
      () async {
        final store = _RecordingRejectionStore()..failRecent = true;
        final starter = _RecordingStarter();
        final cubit = TriggersCubit(starter: starter)
          ..useClock(() => now)
          ..useRejectionStore(store);
        addTearDown(cubit.close);

        await cubit.useTriggers([_spec('daily')]);
        expect(cubit.state.rejections, isEmpty);

        final next = await cubit.handle(
          TriggerEvent('chain-1', TriggerEvent.defaultMaxDepth),
          triggerId: 'daily',
          profile: 'assistant',
          input: 'go',
        );

        expect(next, isNull);
        expect(cubit.state.rejections, hasLength(1));
        expect(store.appended, hasLength(1));
      },
    );

    test('an admitted fire is never recorded as a rejection', () async {
      final starter = _RecordingStarter();
      final store = _RecordingRejectionStore();
      final cubit = TriggersCubit(starter: starter)
        ..useClock(() => now)
        ..useRejectionStore(store);
      await cubit.useTriggers([_spec('daily')]);
      addTearDown(cubit.close);

      final next = await cubit.handle(
        TriggerEvent('chain-1', 0),
        triggerId: 'daily',
        profile: 'assistant',
        input: 'go',
      );

      expect(next, isNotNull);
      expect(starter.starts, hasLength(1));
      expect(store.appended, isEmpty);
      expect(cubit.state.rejections, isEmpty);
    });
  });
}

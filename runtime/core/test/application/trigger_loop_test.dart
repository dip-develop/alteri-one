// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A trigger that reacts to its own event terminates at the depth limit
/// (docs/spec/domain.md, sections 8.7 and 8.11; docs/plan/M9.md Step 4).
library;

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// A [TriggerRunStarterPort] that records each start and, in a real run, would
/// emit the next event in the chain; here the test feeds it back.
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

void main() {
  setUp(applyBlocDefaults);

  test(
    'a trigger reacting to its own event stops at the depth limit',
    () async {
      final starter = _RecordingStarter();
      final cubit = TriggersCubit(starter: starter)
        ..useClock(() => DateTime(2026, 3, 10, 10, 15));
      await cubit.useTriggers([
        TriggerSpec(id: 'self', profile: 'assistant', cron: '0 9 * * *'),
      ]);
      addTearDown(cubit.close);

      // The original trigger fires at depth 0; each run reacts by emitting the
      // next event in the same chain, which the trigger feeds back in.
      TriggerEvent? event = TriggerEvent('chain-loop', 0);
      var admitted = 0;
      while (event != null) {
        event = await cubit.handle(
          event,
          triggerId: 'self',
          profile: 'assistant',
          input: 'react',
        );
        if (event != null) admitted++;
      }

      // Depths 0, 1, 2 are admitted (defaultMaxDepth = 3); depth 3 is rejected,
      // so the chain terminates and no further run starts.
      expect(admitted, TriggerEvent.defaultMaxDepth);
      expect(starter.starts, hasLength(TriggerEvent.defaultMaxDepth));
      expect(cubit.state.rejections, hasLength(1));
      expect(
        cubit.state.rejections.single.reason,
        TriggerRejectionReason.depthExceeded,
      );
      expect(cubit.state.rejections.single.depth, TriggerEvent.defaultMaxDepth);
    },
  );
}

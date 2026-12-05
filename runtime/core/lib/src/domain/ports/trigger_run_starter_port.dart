// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../run.dart';

/// Starts a run on behalf of a trigger
/// (docs/spec/domain.md, sections 8.7 and 8.10; docs/plan/M9.md Step 3).
///
/// A narrow seam so the scheduler holds no policy and no `dart:io`: the daemon
/// adapts it to the run registry, and a test supplies a fake. The scheduler
/// never depends on the registry or the HTTP layer directly
/// (runtime/core/AGENTS.md).
abstract interface class TriggerRunStarterPort {
  /// Starts a run in [mode] for [profile] with [input], on behalf of the
  /// trigger identified by [triggerId].
  Future<void> start({
    required String triggerId,
    required String profile,
    required String input,
    required RunMode mode,
  });
}

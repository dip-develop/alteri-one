// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// One loaded trigger the diagnostics pane renders.
final class TriggerInfo {
  const new({
    required this.id,
    required this.profile,
    required this.enabled,
    this.lastFired,
    this.nextFire,
  });

  /// The trigger identifier.
  final String id;

  /// The profile the trigger starts a run in.
  final String profile;

  /// Whether the trigger is enabled.
  final bool enabled;

  /// When the trigger last fired, or `null` if it never did.
  final DateTime? lastFired;

  /// When the trigger is next scheduled to fire, or `null` when it is not
  /// scheduled (a webhook trigger, for example).
  final DateTime? nextFire;
}

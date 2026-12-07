// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// An event that starts or continues a chain of runs
/// (docs/spec/domain.md, section 8.7).
///
/// An event produced by a run receives `depth + 1` and the same `chainId`.
/// The default depth limit is 3; exceeding it rejects the event and records it
/// in the durable rejection log (ADR-0047).
final class TriggerEvent(
  /// Identifies the chain; shared by the runs it produces.
  final String chainId,

  /// Distance from the original trigger; bounded by the depth limit.
  final int depth,
) {
  /// The default maximum depth of a chain.
  static const defaultMaxDepth = 3;

  /// The event this run produces in the same chain.
  TriggerEvent next() => TriggerEvent(chainId, depth + 1);

  /// Whether an event at this depth is still within [maxDepth].
  bool withinDepth({int maxDepth = defaultMaxDepth}) => depth < maxDepth;
}

/// Why a trigger event was rejected before it started a run
/// (docs/spec/domain.md, section 8.7; docs/spec/security.md, section 17.1).
enum TriggerRejectionReason {
  /// The event's `depth` was at or over the chain depth limit.
  depthExceeded,

  /// Firing now would exceed the trigger's `max_per_hour`.
  rateLimited,

  /// The trigger is disabled.
  disabled,
}

/// A trigger event that was rejected and recorded in the rejection log instead
/// of starting a run (docs/spec/domain.md, section 8.7; ADR-0047).
///
/// A rejection is never a side effect, so no run is created for it. The cubit
/// keeps the observable log in `TriggersState.rejections` and persists it
/// through `TriggerRejectionStorePort`.
final class TriggerRejection(
  /// The trigger whose event was rejected.
  final String triggerId,

  /// The chain the rejected event belonged to.
  final String chainId,

  /// The depth the event carried when it was rejected.
  final int depth,

  /// Why the event was rejected.
  final TriggerRejectionReason reason,

  /// When the event was rejected.
  final DateTime at,
) {
  /// The JSON form stored in the `rejections` box (docs/spec/storage.md,
  /// section 15.1).
  Map<String, Object?> toJson() => {
    'v': 1,
    'triggerId': triggerId,
    'chainId': chainId,
    'depth': depth,
    'reason': reason.name,
    'at': at.toUtc().toIso8601String(),
  };

  /// Decodes a stored rejection; a record without `v` is read as version 1.
  factory fromJson(Map<String, dynamic> json) {
    final v = json['v'] ?? 1;
    if (v != 1) {
      throw FormatException('unsupported trigger rejection version $v');
    }
    return TriggerRejection(
      json['triggerId'] as String,
      json['chainId'] as String,
      json['depth'] as int,
      TriggerRejectionReason.values.byName(json['reason'] as String),
      DateTime.parse(json['at'] as String),
    );
  }
}

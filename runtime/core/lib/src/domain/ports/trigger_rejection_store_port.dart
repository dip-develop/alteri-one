// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../trigger.dart';

/// Persistence of rejected trigger events outside a run
/// (docs/spec/storage.md, sections 15.1 and 15.3; ADR-0047).
///
/// A rejected event has no `RunId`, so it cannot go in the run-scoped journal.
/// This port stores it in its own box so the observable rejection log survives a
/// restart. The daemon owns the box and adapts the port to it, the same hand-off
/// shape used for the journal and the trigger store, so the cubit holds no
/// `dart:io` and no Hive.
///
/// **Retention.** The store keeps the newest [retention] rejections per trigger
/// and evicts the oldest when a trigger grows past that bound. History is
/// therefore bounded, not an audit log: a rejection older than the newest
/// [retention] of its trigger is gone.
///
/// **Failure.** An implementation may throw, for example when its backing store
/// is unavailable. The admission path swallows such a failure: a rejection that
/// cannot be persisted is still a rejection and must neither start a run nor
/// escape as an exception (ADR-0047).
abstract interface class TriggerRejectionStorePort {
  /// How many rejections one trigger keeps: the single source of the retention
  /// bound for the port and every adapter.
  static const int retention = 200;

  /// Persists [rejection] and flushes it before returning.
  Future<void> append(TriggerRejection rejection);

  /// Returns the newest [limit] rejections across all triggers, oldest first.
  Future<List<TriggerRejection>> recent({int limit = retention});

  /// Returns the newest [limit] rejections of trigger [id], oldest first.
  Future<List<TriggerRejection>> forTrigger(String id, {int limit = retention});
}

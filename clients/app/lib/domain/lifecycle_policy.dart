// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// App lifecycle phases, named after Flutter's `AppLifecycleState` so the
/// presentation layer can map states one-to-one without importing Flutter
/// into the domain.
enum AppLifecyclePhase { resumed, inactive, paused, hidden, detached }

/// Whether the connection should be left alone, torn down, or restored.
enum LifecycleAction { none, suspend, resume }

/// Decides the connection action for a lifecycle [phase].
///
/// Desktop ignores every phase: losing focus is routine there and must not
/// churn the subscription. On mobile, `inactive` is also `none`: it covers
/// transient foreground interruptions that return without backgrounding, so
/// suspending there would drop the subscription needlessly.
LifecycleAction decideLifecycleAction({
  required bool isMobile,
  required AppLifecyclePhase phase,
}) {
  if (!isMobile) return LifecycleAction.none;
  return switch (phase) {
    AppLifecyclePhase.resumed => LifecycleAction.resume,
    AppLifecyclePhase.inactive => LifecycleAction.none,
    AppLifecyclePhase.paused ||
    AppLifecyclePhase.hidden ||
    AppLifecyclePhase.detached => LifecycleAction.suspend,
  };
}

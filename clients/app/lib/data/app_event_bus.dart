// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:injectable/injectable.dart';

import '../domain/app_event.dart';

/// A broadcast bus that carries mapped [AppEvent]s from the connection layer to
/// the run and approval presenters.
///
/// One instance is registered in the container, so a bloc built before the
/// daemon connects already listens when the first event arrives.
@lazySingleton
final class AppEventBus {
  final StreamController<AppEvent> _controller =
      StreamController<AppEvent>.broadcast();

  /// The broadcast stream of mapped events.
  Stream<AppEvent> get events => _controller.stream;

  /// Publishes [event] to every listener.
  void add(AppEvent event) => _controller.add(event);

  /// Closes the bus; used when the container is torn down.
  Future<void> close() => _controller.close();
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The lifecycle state of a registered extension as `GET /v1/extensions`
/// reports it.
enum ExtensionState {
  /// The extension is serving tools.
  loaded,

  /// The extension is shutting down.
  draining,

  /// The extension failed and serves no tools.
  crashed,

  /// The extension is registered but not running.
  stopped,

  /// A state this client does not know; [ExtensionInfo.stateName] keeps the
  /// raw name so it is still shown.
  unknown,
}

/// One extension entry the diagnostics pane renders.
final class ExtensionInfo {
  const new({required this.id, required this.state, required this.stateName});

  /// The extension identifier from its manifest.
  final String id;

  /// The decoded lifecycle state.
  final ExtensionState state;

  /// The raw lifecycle name from the wire, used as the display label.
  final String stateName;
}

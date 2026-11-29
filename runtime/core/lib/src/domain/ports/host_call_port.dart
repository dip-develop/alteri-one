// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The host-side seam an extension's host-calls are routed through
/// (docs/spec/extensions.md, section 11.7; ADR-0030).
///
/// The concrete [HostApi] (application layer) implements this; the extension
/// transport (infrastructure) holds one per loaded extension and routes each
/// `host.request` frame to [dispatch]. Keeping the seam in the domain layer lets
/// the transport depend on an abstraction without importing the application
/// type. [dispatch] returns a JSON-native value only; an extension never
/// receives a core object.
abstract interface class HostCallPort {
  /// Runs the host operation [op] with [args] and returns a JSON-native result.
  ///
  /// Throws a host-call exception (`HostCallForbidden`, `InvalidPathException`,
  /// `InvalidRequestException`, `ShellRejectedException`) the transport maps to
  /// a `host.error` frame; an unknown [op] throws
  /// [InvalidRequestException].
  Future<Object?> dispatch(String op, Map<String, Object?> args);
}

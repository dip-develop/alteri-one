// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The connection lifecycle the client shell renders
/// (docs/spec/clients-cli.md, section 20).
enum ConnectionStatus {
  /// Probing `/v1/info`, `/v1/health`, and the protocol version.
  connecting,

  /// Info, version, and health all succeeded and the event stream is open.
  connected,

  /// The event stream ended; the client is subscribing again from `since`.
  reconnecting,

  /// The daemon rejected the token (HTTP 401 or 403).
  unauthorized,

  /// The daemon speaks a protocol major version this client does not support.
  versionMismatch,

  /// The daemon announced `server.shutdown`; no automatic resubscribe.
  shuttingDown,
}

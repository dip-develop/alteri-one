// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Why a manifest failed verification.
enum VerificationFailureReason {
  /// The manifest has no `key_id`, so no trust entry can be selected.
  missingKeyId,

  /// The `key_id` does not name a key in the trust anchor.
  unknownKey,

  /// The trusted key is past its `not_after` instant.
  revokedKey,

  /// The module's SHA-256 does not match the manifest `sha256`.
  hashMismatch,

  /// The signature is absent, not hex, or not valid for the signed payload.
  badSignature,

  /// The manifest JSON does not have the expected shape.
  malformedManifest,
}

/// A manifest rejection with a machine-readable [reason].
final class VerificationFailure implements Exception {
  /// Creates a failure for [reason] with a human-readable [message].
  const new(this.reason, this.message);

  /// The category of the failure.
  final VerificationFailureReason reason;

  /// A description for logs and diagnostics.
  final String message;

  @override
  String toString() => 'VerificationFailure(${reason.name}): $message';
}

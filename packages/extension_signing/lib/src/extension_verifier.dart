// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import 'extension_signer.dart';
import 'hex.dart';
import 'sha256_hex.dart';
import 'trust_anchor.dart';
import 'verification_failure.dart';

/// Verifies a loaded extension's manifest against a [TrustAnchor].
///
/// The checks run in a fixed order so a failure names the first broken link:
/// `key_id` present, key trusted, key not past `not_after`, module sha256,
/// Ed25519 signature over `canonicalJson(manifestJson)`, then manifest parsing.
/// Every failure throws [VerificationFailure] (docs/security/signing.md).
final class ExtensionVerifier {
  /// Creates a verifier over [anchor]. [signer] defaults to [ExtensionSigner];
  /// [clock] defaults to [DateTime.now] and is injectable for tests.
  new({
    required this.anchor,
    ExtensionSigner? signer,
    DateTime Function()? clock,
  }) : _signer = signer ?? ExtensionSigner(),
       _clock = clock ?? DateTime.now;

  /// The trusted keys this verifier accepts.
  final TrustAnchor anchor;

  final ExtensionSigner _signer;
  final DateTime Function() _clock;

  /// Verifies [manifestJson] and [moduleBytes] and returns the parsed manifest.
  ///
  /// Throws [VerificationFailure] when any check fails; never returns a
  /// manifest that failed one.
  Future<ExtensionManifest> verify({
    required Map<String, Object?> manifestJson,
    required List<int> moduleBytes,
  }) async {
    final keyId = manifestJson['key_id'];
    if (keyId == null) {
      throw const VerificationFailure(
        VerificationFailureReason.missingKeyId,
        'manifest has no key_id',
      );
    }
    if (keyId is! String || keyId.isEmpty) {
      throw const VerificationFailure(
        VerificationFailureReason.malformedManifest,
        'key_id is not a non-empty string',
      );
    }

    final trusted = anchor.lookup(keyId);
    if (trusted == null) {
      throw VerificationFailure(
        VerificationFailureReason.unknownKey,
        'key_id "$keyId" is not in the trust anchor',
      );
    }

    final notAfter = trusted.notAfter;
    if (notAfter != null && notAfter.isBefore(_clock())) {
      throw VerificationFailure(
        VerificationFailureReason.revokedKey,
        'key_id "$keyId" expired at ${notAfter.toIso8601String()}',
      );
    }

    final expectedHash = manifestJson['sha256'];
    if (expectedHash is! String) {
      throw const VerificationFailure(
        VerificationFailureReason.malformedManifest,
        'sha256 is not a string',
      );
    }
    if (sha256Hex(moduleBytes) != expectedHash) {
      throw const VerificationFailure(
        VerificationFailureReason.hashMismatch,
        'module sha256 does not match the manifest',
      );
    }

    final rawSignature = manifestJson['signature'];
    if (rawSignature is! String) {
      throw const VerificationFailure(
        VerificationFailureReason.badSignature,
        'signature is not a string',
      );
    }
    final List<int> signature;
    try {
      signature = decodeHex(rawSignature);
    } on FormatException catch (error) {
      throw VerificationFailure(
        VerificationFailureReason.badSignature,
        'signature is not hex: ${error.message}',
      );
    }
    final valid = await _signer.verify(
      manifestJson,
      signature,
      publicKey: trusted.publicKey,
    );
    if (!valid) {
      throw const VerificationFailure(
        VerificationFailureReason.badSignature,
        'signature does not match the canonical manifest',
      );
    }

    try {
      return ExtensionManifest.fromJson(
        Map<String, dynamic>.from(manifestJson),
      );
    } catch (error) {
      throw VerificationFailure(
        VerificationFailureReason.malformedManifest,
        'manifest does not parse: $error',
      );
    }
  }
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// One trusted signing key in a [TrustAnchor].
final class TrustedKey {
  /// Creates a trusted key. [notAfter], when set, is the instant the key stops
  /// being trusted; a key past it is treated as revoked.
  const new({required this.keyId, required this.publicKey, this.notAfter});

  /// The identifier the manifest `key_id` field selects this key with.
  final String keyId;

  /// The Ed25519 public key as a hex string.
  final String publicKey;

  /// The last instant the key is trusted, or `null` for no expiry.
  final DateTime? notAfter;
}

/// The set of signing keys a verifier trusts.
///
/// Parsed from `<config>/trust.yaml` as `{keys: [{key_id, public_key,
/// not_after}]}` (docs/security/signing.md). An empty anchor trusts no key, and
/// the absence of the file is a configuration error the caller reports; both
/// fail closed.
final class TrustAnchor {
  /// Creates an anchor over [keys]. An empty list trusts nothing.
  const new({required this.keys});

  /// Parses `{keys: [{key_id, public_key, not_after}]}`.
  ///
  /// `not_after` is an ISO-8601 timestamp and is optional. Throws
  /// [FormatException] when the shape is wrong: a missing or non-list `keys`, a
  /// non-map entry, a missing or non-string `key_id`/`public_key`, or an
  /// unparsable `not_after`.
  factory fromJson(Map<String, Object?> json) {
    final rawKeys = json['keys'];
    if (rawKeys is! List) {
      throw const FormatException('trust anchor: "keys" must be a list');
    }
    final keys = <TrustedKey>[];
    for (final rawKey in rawKeys) {
      if (rawKey is! Map<Object?, Object?>) {
        throw const FormatException('trust anchor: each key must be a map');
      }
      final keyId = rawKey['key_id'];
      if (keyId is! String || keyId.isEmpty) {
        throw const FormatException(
          'trust anchor: "key_id" must be a non-empty string',
        );
      }
      final publicKey = rawKey['public_key'];
      if (publicKey is! String || publicKey.isEmpty) {
        throw const FormatException(
          'trust anchor: "public_key" must be a non-empty string',
        );
      }
      final rawNotAfter = rawKey['not_after'];
      DateTime? notAfter;
      if (rawNotAfter != null) {
        if (rawNotAfter is! String) {
          throw const FormatException(
            'trust anchor: "not_after" must be an ISO-8601 string',
          );
        }
        notAfter = DateTime.parse(rawNotAfter);
      }
      keys.add(
        TrustedKey(keyId: keyId, publicKey: publicKey, notAfter: notAfter),
      );
    }
    return TrustAnchor(keys: keys);
  }

  /// The trusted keys, in file order.
  final List<TrustedKey> keys;

  /// Returns the key whose id is [keyId], or `null` when no key matches.
  TrustedKey? lookup(String keyId) {
    for (final key in keys) {
      if (key.keyId == keyId) return key;
    }
    return null;
  }
}

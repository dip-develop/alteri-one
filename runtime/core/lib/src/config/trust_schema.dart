// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:schemantic/schemantic.dart';

part 'trust_schema.g.dart';

/// The JSON Schema of the extension trust anchor `<config>/trust.yaml`
/// (docs/spec/extensions.md, section 11.4; docs/security/signing.md).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// loader resolves `not_after`, the public key bytes, and a `revoked` key into
/// the verifier's [TrustAnchor](package:alteri_one_extension_signing); those are
/// semantic checks the plain shape cannot express.
@Schema(additionalProperties: false)
abstract class $ExtensionTrust {
  /// The trusted signing keys, each selected by a manifest `key_id`.
  List<$TrustKey> get keys;
}

/// The permitted `status` values of a trust entry.
///
/// `revoked` is resolved by the loader to a past `not_after`, so a manifest
/// that still names the key fails `revokedKey` (docs/security/signing.md).
abstract final class TrustKeyStatus {
  /// The key is trusted until `not_after` (or indefinitely).
  static const String active = 'active';

  /// The key is revoked; the loader expires it.
  static const String revoked = 'revoked';
}

/// One trusted key entry of `<config>/trust.yaml` (section 11.4).
@Schema(additionalProperties: false)
abstract class $TrustKey {
  /// The identifier a manifest `key_id` selects this key with.
  @Field(name: 'key_id')
  String get keyId;

  /// The Ed25519 public key as a hex string.
  @Field(name: 'public_key')
  String get publicKey;

  /// `active` (the default) or `revoked`; a revoked key is treated as past
  /// `not_after`, so a manifest that still names it fails `revokedKey`.
  @Field(defaultValue: TrustKeyStatus.active)
  String? get status;

  /// The last instant the key is trusted, as an ISO-8601 string.
  @Field(name: 'not_after')
  String? get notAfter;

  /// When the key was revoked, informational only.
  @Field(name: 'revoked_at')
  String? get revokedAt;
}

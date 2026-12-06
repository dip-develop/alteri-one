// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0
//
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: prefer_const_constructors, unnecessary_type_name_in_constructor

part of 'trust_schema.dart';

// **************************************************************************
// SchemaGenerator
// **************************************************************************

/// The JSON Schema of the extension trust anchor `<config>/trust.yaml`
/// (docs/spec/extensions.md, section 11.4; docs/security/signing.md).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// loader resolves `not_after`, the public key bytes, and a `revoked` key into
/// the verifier's [TrustAnchor](package:alteri_one_extension_signing); those are
/// semantic checks the plain shape cannot express.
base class ExtensionTrust {
  /// Creates a [ExtensionTrust] from a JSON map.
  factory ExtensionTrust.fromJson(Map<String, dynamic> json) =>
      $schema.parse(json);

  ExtensionTrust._(this._json);

  ExtensionTrust({required List<TrustKey> keys}) {
    _json = {'keys': keys.map((e) => e.toJson()).toList()};
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [ExtensionTrust].
  static const SchemanticType<ExtensionTrust> $schema =
      _ExtensionTrustTypeFactory();

  /// The trusted signing keys, each selected by a manifest `key_id`.
  List<TrustKey> get keys {
    return (_json['keys'] as List)
        .map((e) => TrustKey.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// The trusted signing keys, each selected by a manifest `key_id`.
  set keys(List<TrustKey> value) {
    _json['keys'] = value.map((e) => e.toJson()).toList();
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [ExtensionTrust] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _ExtensionTrustTypeFactory extends SchemanticType<ExtensionTrust> {
  const _ExtensionTrustTypeFactory();

  @override
  ExtensionTrust parse(Object? json) {
    return ExtensionTrust._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'ExtensionTrust',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'keys': <String, Object?>{
          'type': 'array',
          'items': <String, Object?>{r'$ref': r'#/$defs/TrustKey'},
        },
      },
      'required': ['keys'],
      'additionalProperties': false,
    },
    dependencies: [TrustKey.$schema],
  );
}

/// One trusted key entry of `<config>/trust.yaml` (section 11.4).
base class TrustKey {
  /// Creates a [TrustKey] from a JSON map.
  factory TrustKey.fromJson(Map<String, dynamic> json) => $schema.parse(json);

  TrustKey._(this._json);

  TrustKey({
    required String keyId,
    required String publicKey,
    String? status,
    String? notAfter,
    String? revokedAt,
  }) {
    _json = {
      'key_id': keyId,
      'public_key': publicKey,
      'status': ?status,
      'not_after': ?notAfter,
      'revoked_at': ?revokedAt,
    };
  }

  late final Map<String, dynamic> _json;

  /// The JSON schema and type descriptor for [TrustKey].
  static const SchemanticType<TrustKey> $schema = _TrustKeyTypeFactory();

  /// The identifier a manifest `key_id` selects this key with.
  String get keyId {
    return _json['key_id'] as String;
  }

  /// The identifier a manifest `key_id` selects this key with.
  set keyId(String value) {
    _json['key_id'] = value;
  }

  /// The Ed25519 public key as a hex string.
  String get publicKey {
    return _json['public_key'] as String;
  }

  /// The Ed25519 public key as a hex string.
  set publicKey(String value) {
    _json['public_key'] = value;
  }

  /// `active` (the default) or `revoked`; a revoked key is treated as past
  /// `not_after`, so a manifest that still names it fails `revokedKey`.
  String? get status {
    return _json['status'] as String?;
  }

  /// `active` (the default) or `revoked`; a revoked key is treated as past
  /// `not_after`, so a manifest that still names it fails `revokedKey`.
  set status(String? value) {
    if (value == null) {
      _json.remove('status');
    } else {
      _json['status'] = value;
    }
  }

  /// The last instant the key is trusted, as an ISO-8601 string.
  String? get notAfter {
    return _json['not_after'] as String?;
  }

  /// The last instant the key is trusted, as an ISO-8601 string.
  set notAfter(String? value) {
    if (value == null) {
      _json.remove('not_after');
    } else {
      _json['not_after'] = value;
    }
  }

  /// When the key was revoked, informational only.
  String? get revokedAt {
    return _json['revoked_at'] as String?;
  }

  /// When the key was revoked, informational only.
  set revokedAt(String? value) {
    if (value == null) {
      _json.remove('revoked_at');
    } else {
      _json['revoked_at'] = value;
    }
  }

  @override
  String toString() {
    return _json.toString();
  }

  /// Serializes this [TrustKey] to a JSON map.
  Map<String, dynamic> toJson() {
    return _json;
  }
}

base class _TrustKeyTypeFactory extends SchemanticType<TrustKey> {
  const _TrustKeyTypeFactory();

  @override
  TrustKey parse(Object? json) {
    return TrustKey._(json as Map<String, dynamic>);
  }

  @override
  JsonSchemaMetadata get schemaMetadata => JsonSchemaMetadata(
    name: 'TrustKey',
    definition: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'key_id': <String, Object?>{'type': 'string'},
        'public_key': <String, Object?>{'type': 'string'},
        'status': <String, Object?>{'type': 'string', 'default': 'active'},
        'not_after': <String, Object?>{'type': 'string'},
        'revoked_at': <String, Object?>{'type': 'string'},
      },
      'required': ['key_id', 'public_key'],
      'additionalProperties': false,
    },
    dependencies: [],
  );
}

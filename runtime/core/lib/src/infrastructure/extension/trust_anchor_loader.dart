// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Loads the extension trust anchor `<config>/trust.yaml`
/// (docs/spec/extensions.md, section 11.4; docs/security/signing.md).
///
/// The loader never throws at startup: a missing file is an empty anchor
/// (fail closed, trusts nothing) and an invalid file is an empty anchor with a
/// secret-free [reason] for `doctor`. The daemon reports the reason through its
/// installer status instead of aborting the whole process, so one bad trust
/// file does not prevent the daemon from starting in a safe state.
library;

import 'dart:io';

import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:yaml/yaml.dart';

import '../../config/trust_schema.dart';

/// Reads `<config>/trust.yaml` into a [TrustAnchor].
final class TrustAnchorLoader {
  /// Creates the loader over [configDir], the configuration directory that
  /// holds `trust.yaml` (`<config>/trust.yaml`, section 11.4).
  new({required this.configDir});

  /// The configuration directory the trust file lives in.
  final Directory configDir;

  String? _reason;

  /// Why the last [load] returned an empty anchor, or `null` when it succeeded
  /// or the file is simply absent. Never contains a key value.
  String? get reason => _reason;

  /// Reads and validates the trust file.
  ///
  /// A missing file yields an empty anchor and a [reason]; a malformed or
  /// invalid file yields an empty anchor and a [reason]. A `status: revoked`
  /// key stays in the anchor with a past `not_after`, so the verifier reports
  /// `revokedKey` for a manifest that still names it (docs/security/signing.md,
  /// Revocation). Never throws for a file or format problem.
  TrustAnchor load() {
    _reason = null;
    final File file = File(_join(configDir.path, 'trust.yaml'));
    if (!file.existsSync()) {
      _reason = 'no trust file at ${file.path}';
      return empty();
    }
    final String text;
    try {
      text = file.readAsStringSync();
    } on FileSystemException catch (error) {
      _reason = 'cannot read ${file.path}: ${error.message}';
      return empty();
    }
    final Object? document;
    try {
      document = loadYaml(text);
    } on YamlException catch (error) {
      _reason = 'invalid trust YAML: ${error.message}';
      return empty();
    }
    if (document is! Map) {
      _reason = 'a trust file must be a YAML mapping';
      return empty();
    }
    final Map<String, Object?> json = _deepPlain(document);
    final String? shapeError = _shapeError(json);
    if (shapeError != null) {
      _reason = 'invalid trust file: $shapeError';
      return empty();
    }

    final ExtensionTrust trust = ExtensionTrust.fromJson(
      Map<String, dynamic>.from(json),
    );
    final Set<String> seen = <String>{};
    for (final TrustKey key in trust.keys) {
      if (!seen.add(key.keyId)) {
        _reason = 'duplicate key_id "${key.keyId}"';
        return empty();
      }
    }

    final List<TrustedKey> keys = <TrustedKey>[];
    for (final TrustKey key in trust.keys) {
      final List<int> publicKey;
      try {
        publicKey = decodeHex(key.publicKey);
      } on FormatException {
        _reason = 'key_id "${key.keyId}" has a public_key that is not hex';
        return empty();
      }
      if (publicKey.length != 32) {
        _reason = 'key_id "${key.keyId}" public_key is not 32 bytes';
        return empty();
      }
      DateTime? notAfter;
      final String? rawNotAfter = key.notAfter;
      if (rawNotAfter != null) {
        try {
          notAfter = DateTime.parse(rawNotAfter);
        } on FormatException {
          _reason = 'key_id "${key.keyId}" not_after is not ISO-8601';
          return empty();
        }
      }
      if (key.status == TrustKeyStatus.revoked) {
        // Expire the key in the past instead of dropping it, so a manifest that
        // still carries this key_id reports `revokedKey` rather than
        // `unknownKey` (docs/security/signing.md, Revocation).
        notAfter = DateTime.utc(1970);
      }
      keys.add(
        TrustedKey(
          keyId: key.keyId,
          publicKey: key.publicKey,
          notAfter: notAfter,
        ),
      );
    }
    return TrustAnchor(keys: keys);
  }

  /// An anchor that trusts no key.
  static TrustAnchor empty() => const TrustAnchor(keys: <TrustedKey>[]);

  // `schemantic` exposes `$schema.validate` only asynchronously, while this
  // loader must stay synchronous for the composition root. The check below
  // enforces the same rules the generated schema declares, so an unknown key,
  // a missing required field, or a wrong type is reported before the generated
  // model is read.
  String? _shapeError(Map<String, Object?> json) {
    const rootKeys = <String>{'keys'};
    for (final String key in json.keys) {
      if (!rootKeys.contains(key)) return 'unknown key "$key"';
    }
    final Object? rawKeys = json['keys'];
    if (rawKeys == null) return 'missing "keys"';
    if (rawKeys is! List) return '"keys" must be a list';

    const entryKeys = <String>{
      'key_id',
      'public_key',
      'status',
      'not_after',
      'revoked_at',
    };
    for (var index = 0; index < rawKeys.length; index++) {
      final Object? raw = rawKeys[index];
      if (raw is! Map) return 'keys[$index] must be a mapping';
      final Map<String, Object?> entry = _deepPlain(raw);
      for (final String key in entry.keys) {
        if (!entryKeys.contains(key)) {
          return 'keys[$index] has unknown key "$key"';
        }
      }
      final Object? keyId = entry['key_id'];
      if (keyId is! String || keyId.isEmpty) {
        return 'keys[$index] needs a non-empty "key_id"';
      }
      final Object? publicKey = entry['public_key'];
      if (publicKey is! String || publicKey.isEmpty) {
        return 'keys[$index] needs a non-empty "public_key"';
      }
      final Object? status = entry['status'];
      if (status != null && status is! String) {
        return 'keys[$index] "status" must be a string';
      }
      if (status is String &&
          status != TrustKeyStatus.active &&
          status != TrustKeyStatus.revoked) {
        return 'keys[$index] has invalid "status" "$status"';
      }
      final Object? notAfter = entry['not_after'];
      if (notAfter != null && notAfter is! String) {
        return 'keys[$index] "not_after" must be a string';
      }
      final Object? revokedAt = entry['revoked_at'];
      if (revokedAt != null && revokedAt is! String) {
        return 'keys[$index] "revoked_at" must be a string';
      }
    }
    return null;
  }

  Map<String, Object?> _deepPlain(Map<Object?, Object?> document) => {
    for (final MapEntry(:key, :value) in document.entries)
      key.toString(): _deepValue(value),
  };

  Object? _deepValue(Object? value) {
    if (value is Map) {
      return _deepPlain(value);
    }
    if (value is List) {
      return [for (final Object? item in value) _deepValue(item)];
    }
    return value;
  }

  static String _join(String a, String b) {
    final separator = Platform.pathSeparator;
    final base = a.endsWith(separator) ? a.substring(0, a.length - 1) : a;
    return '$base$separator$b';
  }
}

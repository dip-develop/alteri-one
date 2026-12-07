// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:yaml/yaml.dart';

/// Reads and validates the trust anchor at [path].
///
/// Throws [FileSystemException] when the file is missing and [FormatException]
/// when it is malformed, has a duplicate id, a non-hex key, or a key that is not
/// 32 bytes.
TrustAnchor readTrustAnchor(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    throw FileSystemException('trust anchor not found', path);
  }
  final Object? decoded;
  try {
    decoded = loadYaml(file.readAsStringSync());
  } on YamlException catch (error) {
    throw FormatException('invalid trust YAML: ${error.message}');
  }
  if (decoded is! Map) {
    throw FormatException('trust anchor is not a YAML map: $path');
  }
  final anchor = TrustAnchor.fromJson(Map<String, Object?>.from(decoded));
  final seen = <String>{};
  for (final key in anchor.keys) {
    if (!seen.add(key.keyId)) {
      throw FormatException('duplicate key_id "${key.keyId}"');
    }
    final List<int> publicKey;
    try {
      publicKey = decodeHex(key.publicKey);
    } on FormatException {
      throw FormatException(
        'key_id "${key.keyId}" has a public_key that is not hex',
      );
    }
    if (publicKey.length != 32) {
      throw FormatException('key_id "${key.keyId}" public_key is not 32 bytes');
    }
  }
  return anchor;
}

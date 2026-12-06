// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:typed_data';

/// Encodes [bytes] as a lowercase hex string.
///
/// Keys and signatures cross the API as hex strings, never as raw bytes
/// (docs/security/signing.md).
String encodeHex(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// Decodes a hex string into bytes.
///
/// Accepts uppercase and lowercase digits and throws [FormatException] for an
/// empty string, an odd length, or a character outside `0-9a-fA-F`.
Uint8List decodeHex(String hex) {
  final length = hex.length;
  if (length.isOdd) {
    throw FormatException('hex string has odd length: $length');
  }
  if (!_hexPattern.hasMatch(hex)) {
    throw const FormatException(
      'hex string must contain only characters 0-9a-fA-F',
    );
  }
  final bytes = Uint8List(length ~/ 2);
  for (var i = 0; i < length; i += 2) {
    bytes[i ~/ 2] = int.parse(hex.substring(i, i + 2), radix: 16);
  }
  return bytes;
}

final _hexPattern = RegExp(r'^[0-9a-fA-F]+$');

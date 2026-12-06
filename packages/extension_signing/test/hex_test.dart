// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

void main() {
  group('decodeHex', () {
    test('decodes lowercase and uppercase digits', () {
      expect(decodeHex('00FFa1'), <int>[0x00, 0xFF, 0xA1]);
    });

    test('rejects a leading plus sign', () {
      // `int.parse(..., radix: 16)` accepts `+f`; decoding must not.
      expect(() => decodeHex('+f'), throwsFormatException);
    });

    test('rejects a leading minus sign', () {
      // `int.parse(..., radix: 16)` accepts `-1`; decoding must not.
      expect(() => decodeHex('-1'), throwsFormatException);
    });

    test('rejects an odd length', () {
      expect(() => decodeHex('abc'), throwsFormatException);
    });

    test('rejects a non-hex character', () {
      expect(() => decodeHex('zz'), throwsFormatException);
    });

    test('rejects an empty string', () {
      expect(() => decodeHex(''), throwsFormatException);
    });
  });
}

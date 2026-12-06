// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

void main() {
  group('sha256Hex', () {
    test('hashes the known vector "abc"', () {
      expect(
        sha256Hex('abc'.codeUnits),
        'ba7816bf8f01cfea414140de5dae2223'
        'b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('hashes the empty input', () {
      expect(
        sha256Hex(const <int>[]),
        'e3b0c44298fc1c149afbf4c8996fb9242'
        '7ae41e4649b934ca495991b7852b855',
      );
    });

    test('returns lowercase hex', () {
      final digest = sha256Hex(const <int>[0, 1, 2, 3]);
      expect(digest, matches(RegExp(r'^[0-9a-f]{64}$')));
    });
  });
}

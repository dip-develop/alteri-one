// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The webhook HMAC-SHA256 verifier (docs/spec/security.md, section 17.1;
/// docs/spikes/m9-triggers-services.md, decision 2; docs/plan/M9.md Step 5).
library;

import 'dart:convert';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

/// The `X-AlteriOne-Signature` header value for [body] under [secret].
String _sign(List<int> body, List<int> secret) {
  final digest = Hmac(sha256, secret).convert(body);
  return 'sha256=${digest.toString()}';
}

void main() {
  final secret = utf8.encode('whsec_test_secret');
  final body = utf8.encode('{"event":"ping","n":1}');

  group('webhook verifier', () {
    test('a valid signature verifies', () {
      final header = _sign(body, secret);

      expect(verify(secret: secret, rawBody: body, header: header), isTrue);
    });

    test('a tampered body does not verify', () {
      final header = _sign(body, secret);
      final tampered = utf8.encode('{"event":"ping","n":2}');

      expect(
        verify(secret: secret, rawBody: tampered, header: header),
        isFalse,
      );
    });

    test('a missing header does not verify', () {
      expect(verify(secret: secret, rawBody: body, header: null), isFalse);
    });

    test('a wrong secret does not verify', () {
      final header = _sign(body, secret);

      expect(
        verify(secret: utf8.encode('other'), rawBody: body, header: header),
        isFalse,
      );
    });

    test('a malformed header does not verify', () {
      // Wrong prefix, non-hex digest, and wrong length are all rejected.
      expect(
        verify(secret: secret, rawBody: body, header: 'sha1=abc'),
        isFalse,
      );
      expect(
        verify(secret: secret, rawBody: body, header: 'sha256=nothex'),
        isFalse,
      );
      expect(
        verify(secret: secret, rawBody: body, header: 'sha256=deadbeef'),
        isFalse,
      );
    });
  });
}

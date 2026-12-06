// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

void main() {
  group('TrustAnchor.fromJson', () {
    test('parses keys and an optional not_after', () {
      final anchor = TrustAnchor.fromJson(<String, Object?>{
        'keys': <Object?>[
          <String, Object?>{
            'key_id': 'owner-2026',
            'public_key': 'aabb',
            'not_after': '2027-01-01T00:00:00Z',
          },
          <String, Object?>{'key_id': 'owner-2025', 'public_key': 'ccdd'},
        ],
      });

      expect(anchor.keys, hasLength(2));
      expect(anchor.keys.first.keyId, 'owner-2026');
      expect(anchor.keys.first.publicKey, 'aabb');
      expect(anchor.keys.first.notAfter, DateTime.utc(2027));
      expect(anchor.keys.last.notAfter, isNull);
    });

    test('throws when keys is missing', () {
      expect(
        () => TrustAnchor.fromJson(<String, Object?>{}),
        throwsFormatException,
      );
    });

    test('throws when keys is not a list', () {
      expect(
        () => TrustAnchor.fromJson(<String, Object?>{'keys': 'nope'}),
        throwsFormatException,
      );
    });

    test('throws when a key has no public_key', () {
      expect(
        () => TrustAnchor.fromJson(<String, Object?>{
          'keys': <Object?>[
            <String, Object?>{'key_id': 'owner-2026'},
          ],
        }),
        throwsFormatException,
      );
    });

    test('throws when not_after is not an ISO-8601 string', () {
      expect(
        () => TrustAnchor.fromJson(<String, Object?>{
          'keys': <Object?>[
            <String, Object?>{
              'key_id': 'owner-2026',
              'public_key': 'aabb',
              'not_after': 20270101,
            },
          ],
        }),
        throwsFormatException,
      );
    });
  });

  group('TrustAnchor.lookup', () {
    test('returns null for an unknown key id', () {
      const anchor = TrustAnchor(keys: <TrustedKey>[]);
      expect(anchor.lookup('absent'), isNull);
    });

    test('returns the key with the matching id', () {
      const anchor = TrustAnchor(
        keys: <TrustedKey>[
          TrustedKey(keyId: 'a', publicKey: 'aa'),
          TrustedKey(keyId: 'b', publicKey: 'bb'),
        ],
      );
      expect(anchor.lookup('b')?.publicKey, 'bb');
    });
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

void main() {
  group('ExtensionSigner', () {
    final signer = ExtensionSigner();

    test('generateKeyPair produces a usable pair', () async {
      final pair = await signer.generateKeyPair();
      expect(pair.publicKey, hasLength(64));
      expect(pair.privateKey, hasLength(64));
    });

    test('sign then verify round-trips', () async {
      final pair = await signer.generateKeyPair();
      final manifest = <String, Object?>{'id': 'weather', 'version': 1};
      final signature = await signer.sign(
        manifest,
        privateKey: pair.privateKey,
      );
      final valid = await signer.verify(
        manifest,
        decodeHex(signature),
        publicKey: pair.publicKey,
      );
      expect(valid, isTrue);
    });

    test('a tampered manifest fails verify', () async {
      final pair = await signer.generateKeyPair();
      final manifest = <String, Object?>{'id': 'weather', 'version': 1};
      final signature = await signer.sign(
        manifest,
        privateKey: pair.privateKey,
      );
      final tampered = <String, Object?>{'id': 'weather', 'version': 2};
      final valid = await signer.verify(
        tampered,
        decodeHex(signature),
        publicKey: pair.publicKey,
      );
      expect(valid, isFalse);
    });

    test('a wrong key fails verify', () async {
      final pair = await signer.generateKeyPair();
      final other = await signer.generateKeyPair();
      final manifest = <String, Object?>{'id': 'weather', 'version': 1};
      final signature = await signer.sign(
        manifest,
        privateKey: pair.privateKey,
      );
      final valid = await signer.verify(
        manifest,
        decodeHex(signature),
        publicKey: other.publicKey,
      );
      expect(valid, isFalse);
    });

    test('publicKeyFromPrivateKey matches generateKeyPair', () async {
      final pair = await signer.generateKeyPair();
      final derived = await signer.publicKeyFromPrivateKey(pair.privateKey);
      expect(derived, pair.publicKey);

      final manifest = <String, Object?>{'id': 'weather'};
      final signature = await signer.sign(
        manifest,
        privateKey: pair.privateKey,
      );
      expect(
        await signer.verify(manifest, decodeHex(signature), publicKey: derived),
        isTrue,
      );
    });
  });

  group('pure Dart', () {
    test('library sources import neither dart:io, yaml nor Flutter', () {
      final lib = Directory('lib');
      final offenders = <String>[];
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        if (source.contains("import 'dart:io'") ||
            source.contains('package:yaml/') ||
            source.contains('package:flutter/')) {
          offenders.add(entity.path);
        }
      }
      expect(offenders, isEmpty);
    });
  });
}

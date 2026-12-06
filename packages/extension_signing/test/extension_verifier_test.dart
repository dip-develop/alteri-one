// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

const _moduleBytes = <int>[0x01, 0x02, 0x03, 0x04];
final _now = DateTime.utc(2026, 12, 5);

void main() {
  final signer = ExtensionSigner();

  Future<({String publicKey, String privateKey})> newPair() =>
      signer.generateKeyPair();

  Future<Map<String, Object?>> signedManifest({
    required String privateKey,
    String keyId = 'owner',
    String? sha256,
  }) async {
    final manifest = <String, Object?>{
      'id': 'weather',
      'version': '1.0.0',
      'contract': '^0.8.0',
      'sdk': '^0.1.0',
      'target': 'runtime',
      'provides': <String, Object?>{
        'tools': <String>['forecast'],
        'triggers': <String>[],
        'channels': <String>[],
        'context': <String>[],
        'memory_backend': false,
        'skills': <String>[],
      },
      'permissions': <String>[],
      'sha256': sha256 ?? sha256Hex(_moduleBytes),
      'key_id': keyId,
    };
    manifest['signature'] = await signer.sign(manifest, privateKey: privateKey);
    return manifest;
  }

  TrustAnchor anchorFor(
    String publicKey, {
    String keyId = 'owner',
    DateTime? notAfter,
  }) => TrustAnchor(
    keys: <TrustedKey>[
      TrustedKey(keyId: keyId, publicKey: publicKey, notAfter: notAfter),
    ],
  );

  Matcher failsWith(VerificationFailureReason reason) => throwsA(
    isA<VerificationFailure>().having((f) => f.reason, 'reason', reason),
  );

  test('accepts a valid manifest and module', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey);
    final verified = await ExtensionVerifier(
      anchor: anchorFor(pair.publicKey),
      clock: () => _now,
    ).verify(manifestJson: manifest, moduleBytes: _moduleBytes);

    expect(verified, isA<ExtensionManifest>());
    expect(verified.id, 'weather');
    expect(verified.version, '1.0.0');
    expect(verified.keyId, 'owner');
  });

  test('missing key_id fails with missingKeyId', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey)
      ..remove('key_id');
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.missingKeyId),
    );
  });

  test('unknown key_id fails with unknownKey', () async {
    final pair = await newPair();
    final manifest = await signedManifest(
      privateKey: pair.privateKey,
      keyId: 'other',
    );
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.unknownKey),
    );
  });

  test('a key past not_after fails with revokedKey', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey);
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey, notAfter: DateTime.utc(2026, 12, 4)),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.revokedKey),
    );
  });

  test('a wrong module hash fails with hashMismatch', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey);
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: const <int>[9, 9, 9]),
      failsWith(VerificationFailureReason.hashMismatch),
    );
  });

  test('a tampered signed field fails with badSignature', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey);
    manifest['version'] = '2.0.0';
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.badSignature),
    );
  });

  test('a missing signature fails with badSignature', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey)
      ..remove('signature');
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.badSignature),
    );
  });

  test('a non-hex signature fails with badSignature', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey);
    manifest['signature'] = 'not-hex';
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.badSignature),
    );
  });

  test('a non-string key_id fails with malformedManifest', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey);
    manifest['key_id'] = 42;
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.malformedManifest),
    );
  });

  test('a non-string sha256 fails with malformedManifest', () async {
    final pair = await newPair();
    final manifest = await signedManifest(privateKey: pair.privateKey);
    manifest['sha256'] = 42;
    await expectLater(
      ExtensionVerifier(
        anchor: anchorFor(pair.publicKey),
        clock: () => _now,
      ).verify(manifestJson: manifest, moduleBytes: _moduleBytes),
      failsWith(VerificationFailureReason.malformedManifest),
    );
  });
}

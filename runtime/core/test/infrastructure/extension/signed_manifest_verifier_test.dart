// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The signing-backed `ManifestVerifier` (docs/spec/extensions.md, section
/// 11.4; docs/security/signing.md): it resolves `<module>.json`, reads the
/// module bytes, and maps every verification failure to `ExtensionRejected`
/// with the cause named.
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

Map<String, Object?> _manifestJson({
  required String id,
  required String sha256,
  required String keyId,
}) => <String, Object?>{
  'id': id,
  'version': '1.0.0',
  'contract': '2.0.0',
  'sdk': '3.14.0',
  'target': 'linux-x64',
  'provides': <String, Object?>{
    'tools': <String>['forecast'],
    'triggers': <String>[],
    'channels': <String>[],
    'context': <String>[],
    'memory_backend': false,
    'skills': <String>[],
  },
  'permissions': <String>['net:api.open-meteo.com'],
  'sha256': sha256,
  'signature': '',
  'key_id': keyId,
};

void main() {
  late Directory dir;
  late ExtensionSigner signer;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('signed_verifier_test_');
    signer = ExtensionSigner();
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  File moduleFile(String name) =>
      File('${dir.path}${Platform.pathSeparator}$name');

  /// Writes a signed module/sidecar pair and returns the pair's paths.
  Future<({File module, Map<String, Object?> manifest, String publicKey})>
  signedPair({
    String id = 'weather',
    String keyId = 'owner',
    List<int>? moduleBytes,
  }) async {
    final pair = await signer.generateKeyPair();
    final bytes = moduleBytes ?? utf8.encode('module bytes for $id');
    final module = moduleFile('$id.aot')..writeAsBytesSync(bytes);
    final manifest = _manifestJson(
      id: id,
      sha256: sha256Hex(bytes),
      keyId: keyId,
    );
    manifest['signature'] = await signer.sign(
      manifest,
      privateKey: pair.privateKey,
    );
    File('${module.path}.json').writeAsStringSync(jsonEncode(manifest));
    return (module: module, manifest: manifest, publicKey: pair.publicKey);
  }

  SignedManifestVerifier verifierFor(String publicKey, {DateTime? notAfter}) =>
      SignedManifestVerifier(
        verifier: ExtensionVerifier(
          anchor: TrustAnchor(
            keys: <TrustedKey>[
              TrustedKey(
                keyId: 'owner',
                publicKey: publicKey,
                notAfter: notAfter,
              ),
            ],
          ),
        ),
      );

  test('a valid module and sidecar verify', () async {
    final pair = await signedPair();
    final ExtensionManifest manifest = await verifierFor(pair.publicKey)
        .verify(pair.module.uri);

    expect(manifest.id, 'weather');
    expect(manifest.keyId, 'owner');
  });

  test('a missing sidecar is rejected by name', () async {
    final pair = await signedPair();
    File('${pair.module.path}.json').deleteSync();

    await expectLater(
      verifierFor(pair.publicKey).verify(pair.module.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          contains('missing sidecar manifest'),
        ),
      ),
    );
  });

  test('a module path that is not a file is rejected', () async {
    final missing = moduleFile('absent.aot');

    await expectLater(
      verifierFor('ab' * 32).verify(missing.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          contains('extension module not found'),
        ),
      ),
    );
  });

  test('a sidecar that is not JSON is rejected', () async {
    final module = moduleFile('weather.aot')..writeAsBytesSync(<int>[1, 2, 3]);
    File('${module.path}.json').writeAsStringSync('{not json');

    await expectLater(
      verifierFor('ab' * 32).verify(module.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          contains('not valid JSON'),
        ),
      ),
    );
  });

  test('a sha256 mismatch is rejected', () async {
    final pair = await signedPair();
    // Change the module after it was signed.
    pair.module.writeAsBytesSync(<int>[9, 9, 9, 9]);

    await expectLater(
      verifierFor(pair.publicKey).verify(pair.module.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          allOf(contains('hashMismatch'), contains('sha256')),
        ),
      ),
    );
  });

  test('a tampered signature is rejected', () async {
    final pair = await signedPair();
    final manifest = <String, Object?>{
      ...pair.manifest,
      'signature': '00' * 64,
    };
    File('${pair.module.path}.json').writeAsStringSync(jsonEncode(manifest));

    await expectLater(
      verifierFor(pair.publicKey).verify(pair.module.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          allOf(contains('badSignature'), contains('signature')),
        ),
      ),
    );
  });

  test('a missing key_id is rejected', () async {
    final pair = await signedPair();
    final manifest = <String, Object?>{...pair.manifest}..remove('key_id');
    File('${pair.module.path}.json').writeAsStringSync(jsonEncode(manifest));

    await expectLater(
      verifierFor(pair.publicKey).verify(pair.module.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          contains('missingKeyId'),
        ),
      ),
    );
  });

  test('an unknown key_id is rejected', () async {
    final pair = await signedPair(keyId: 'stranger');
    File('${pair.module.path}.json')
        .writeAsStringSync(jsonEncode(pair.manifest));

    await expectLater(
      verifierFor(pair.publicKey).verify(pair.module.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          allOf(contains('unknownKey'), contains('stranger')),
        ),
      ),
    );
  });

  test('an expired key is rejected', () async {
    final pair = await signedPair();

    await expectLater(
      verifierFor(
        pair.publicKey,
        notAfter: DateTime.utc(2000),
      ).verify(pair.module.uri),
      throwsA(
        isA<ExtensionRejected>().having(
          (error) => error.reason,
          'reason',
          contains('revokedKey'),
        ),
      ),
    );
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The trust-anchor loader (docs/spec/extensions.md, section 11.4;
/// docs/security/signing.md): a missing or invalid file fails closed, a
/// revoked key stays in the anchor so the verifier reports `revokedKey`, and
/// `not_after` is preserved.
library;

import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

void main() {
  late Directory config;

  setUp(() async {
    config = await Directory.systemTemp.createTemp('trust_loader_test_');
  });

  tearDown(() async {
    if (config.existsSync()) await config.delete(recursive: true);
  });

  TrustAnchorLoader loader() => TrustAnchorLoader(configDir: config);

  void writeTrust(String contents) {
    File('${config.path}${Platform.pathSeparator}trust.yaml')
        .writeAsStringSync(contents);
  }

  test('a valid file builds an anchor and preserves not_after', () {
    final String publicKey = 'ab' * 32;
    writeTrust(
      'keys:\n'
      '  - key_id: owner-2026\n'
      '    public_key: $publicKey\n'
      '    not_after: 2027-01-01T00:00:00Z\n',
    );

    final TrustAnchor anchor = loader().load();

    expect(anchor.keys, hasLength(1));
    expect(anchor.keys.single.keyId, 'owner-2026');
    expect(anchor.keys.single.publicKey, publicKey);
    expect(anchor.keys.single.notAfter, DateTime.parse('2027-01-01T00:00:00Z'));
  });

  test('a missing file is an empty anchor with a reason', () {
    final TrustAnchorLoader subject = loader();
    final TrustAnchor anchor = subject.load();

    expect(anchor.keys, isEmpty);
    expect(subject.reason, contains('no trust file'));
  });

  test('malformed YAML is an empty anchor with a reason', () {
    writeTrust('keys: [unterminated\n');
    final TrustAnchorLoader subject = loader();

    expect(subject.load().keys, isEmpty);
    expect(subject.reason, contains('invalid trust YAML'));
  });

  test('an unknown root key is rejected as a schema violation', () {
    writeTrust('keys: []\nbogus: true\n');
    final TrustAnchorLoader subject = loader();

    expect(subject.load().keys, isEmpty);
    expect(subject.reason, contains('unknown key "bogus"'));
  });

  test('an unknown key in an entry is rejected', () {
    writeTrust(
      'keys:\n'
      '  - key_id: owner\n'
      '    public_key: ${'ab' * 32}\n'
      '    bogus: true\n',
    );
    final TrustAnchorLoader subject = loader();

    expect(subject.load().keys, isEmpty);
    expect(subject.reason, contains('unknown key "bogus"'));
  });

  test('a duplicate key_id is rejected', () {
    writeTrust(
      'keys:\n'
      '  - key_id: owner\n'
      '    public_key: ${'ab' * 32}\n'
      '  - key_id: owner\n'
      '    public_key: ${'cd' * 32}\n',
    );
    final TrustAnchorLoader subject = loader();

    expect(subject.load().keys, isEmpty);
    expect(subject.reason, contains('duplicate key_id "owner"'));
  });

  test('a non-hex public key is rejected', () {
    writeTrust('keys:\n  - key_id: owner\n    public_key: not-hex\n');
    final TrustAnchorLoader subject = loader();

    expect(subject.load().keys, isEmpty);
    expect(subject.reason, contains('not hex'));
  });

  test('an unparsable not_after is rejected', () {
    writeTrust(
      'keys:\n'
      '  - key_id: owner\n'
      '    public_key: ${'ab' * 32}\n'
      '    not_after: sometime\n',
    );
    final TrustAnchorLoader subject = loader();

    expect(subject.load().keys, isEmpty);
    expect(subject.reason, contains('not_after is not ISO-8601'));
  });

  test('a revoked key stays in the anchor with a past not_after', () {
    final String publicKey = 'ab' * 32;
    writeTrust(
      'keys:\n'
      '  - key_id: old\n'
      '    public_key: $publicKey\n'
      '    status: revoked\n'
      '    revoked_at: 2026-06-01T00:00:00Z\n',
    );

    final TrustAnchor anchor = loader().load();

    expect(anchor.keys, hasLength(1));
    expect(anchor.keys.single.notAfter, isNotNull);
    expect(anchor.keys.single.notAfter!.isBefore(DateTime.now()), isTrue);
  });

  test('a revoked key makes the verifier report revokedKey', () async {
    final signer = ExtensionSigner();
    final pair = await signer.generateKeyPair();
    writeTrust(
      'keys:\n'
      '  - key_id: old\n'
      '    public_key: ${pair.publicKey}\n'
      '    status: revoked\n',
    );
    final anchor = loader().load();
    final moduleBytes = <int>[1, 2, 3];
    final manifest = <String, Object?>{
      'key_id': 'old',
      'sha256': sha256Hex(moduleBytes),
    };
    manifest['signature'] = await signer.sign(
      manifest,
      privateKey: pair.privateKey,
    );

    await expectLater(
      ExtensionVerifier(anchor: anchor)
          .verify(manifestJson: manifest, moduleBytes: moduleBytes),
      throwsA(
        isA<VerificationFailure>().having(
          (failure) => failure.reason,
          'reason',
          VerificationFailureReason.revokedKey,
        ),
      ),
    );
  });
}

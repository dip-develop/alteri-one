// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The extension installer (docs/spec/extensions.md, section 11.4): it builds
/// the real verifier and approval reader, scans `<data>/extensions` for signed
/// sidecar/module pairs, and skips (never serves) a pair that does not verify.
library;

import 'dart:convert';
import 'dart:io';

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
  late Directory root;
  late Directory config;
  late Directory data;
  late ExtensionSigner signer;
  late String privateKey;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('installer_test_');
    config = Directory('${root.path}/config')..createSync();
    data = Directory('${root.path}/data/extensions')
      ..createSync(recursive: true);
    signer = ExtensionSigner();
    final pair = await signer.generateKeyPair();
    privateKey = pair.privateKey;
    File('${config.path}/trust.yaml').writeAsStringSync(
      'keys:\n  - key_id: owner\n    public_key: ${pair.publicKey}\n',
    );
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  ExtensionInstaller installer() =>
      ExtensionInstaller(configDir: config, dataExtensionsDir: data);

  Future<File> signedPair({
    required String fileName,
    required String id,
    List<int>? moduleBytes,
  }) async {
    final bytes = moduleBytes ?? utf8.encode('module bytes for $id');
    final module = File('${data.path}/$fileName.aot')..writeAsBytesSync(bytes);
    final manifest = _manifestJson(
      id: id,
      sha256: sha256Hex(bytes),
      keyId: 'owner',
    );
    manifest['signature'] = await signer.sign(manifest, privateKey: privateKey);
    File('${module.path}.json').writeAsStringSync(jsonEncode(manifest));
    return module;
  }

  group('install', () {
    test('a missing directory installs nothing', () async {
      data.deleteSync(recursive: true);
      final subject = installer();

      expect(await subject.install(), isEmpty);
      expect(subject.rejected, isEmpty);
    });

    test('an empty directory installs nothing', () async {
      final subject = installer();

      expect(await subject.install(), isEmpty);
      expect(subject.rejected, isEmpty);
    });

    test('a valid pair is served with the id from the manifest', () async {
      // The file name differs from the manifest id on purpose: the id must come
      // from the verified manifest, never from the file name.
      final File module = await signedPair(fileName: 'renamed', id: 'weather');
      final subject = installer();

      final modules = await subject.install();

      expect(modules, hasLength(1));
      expect(modules.single.id, 'weather');
      expect(modules.single.uri, module.uri);
      expect(subject.rejected, isEmpty);
    });

    test('a relative data directory returns an absolute module URI', () async {
      // A relative `<data>` path yields a relative `module.uri`, which
      // `Isolate.spawnUri` would resolve against the host binary's directory, so
      // the installer must return the absolute URI.
      final cwd = Directory.current;
      final nested = await cwd.createTemp('.tmp_relative_installer_');
      addTearDown(() async {
        if (nested.existsSync()) await nested.delete(recursive: true);
      });
      final suffix = nested.path.substring(cwd.path.length + 1);
      final relativeConfig = Directory('$suffix/config')
        ..createSync(recursive: true);
      final relativeData = Directory('$suffix/data/extensions')
        ..createSync(recursive: true);
      File(
        '${relativeConfig.path}/trust.yaml',
      ).writeAsStringSync(File('${config.path}/trust.yaml').readAsStringSync());
      final module = File('${relativeData.path}/weather.aot')
        ..writeAsBytesSync(utf8.encode('relative module'));
      final manifest = _manifestJson(
        id: 'weather',
        sha256: sha256Hex(module.readAsBytesSync()),
        keyId: 'owner',
      );
      manifest['signature'] = await signer.sign(
        manifest,
        privateKey: privateKey,
      );
      File('${module.path}.json').writeAsStringSync(jsonEncode(manifest));

      final subject = ExtensionInstaller(
        configDir: relativeConfig,
        dataExtensionsDir: relativeData,
      );
      final modules = await subject.install();

      expect(modules, hasLength(1));
      expect(modules.single.uri.isAbsolute, isTrue);
      expect(modules.single.uri.scheme, 'file');
    });

    test('a pair whose sidecar fails verification is skipped', () async {
      final File module = await signedPair(fileName: 'weather', id: 'weather');
      // Tamper the module after it was signed.
      module.writeAsBytesSync(<int>[0, 1, 2, 3]);
      final subject = installer();

      final modules = await subject.install();

      expect(modules, isEmpty);
      expect(subject.rejected, hasLength(1));
      expect(subject.rejected.single.id, 'weather');
      expect(subject.rejected.single.reason, contains('hashMismatch'));
    });

    test('a sidecar without a module is skipped', () async {
      File('${data.path}/orphan.aot.json').writeAsStringSync('{}');
      final subject = installer();

      final modules = await subject.install();

      expect(modules, isEmpty);
      expect(subject.rejected, hasLength(1));
      expect(subject.rejected.single.reason, contains('no module'));
    });

    test('the result is sorted by id', () async {
      await signedPair(fileName: 'z', id: 'zeta');
      await signedPair(fileName: 'a', id: 'alpha');
      final subject = installer();

      final modules = await subject.install();

      expect(modules.map((module) => module.id), <String>['alpha', 'zeta']);
    });
  });

  group('status', () {
    test('a valid trust file is configured with a key count', () {
      final ExtensionTrustStatus status = installer().status;

      expect(status.state, ExtensionTrustState.configured);
      expect(status.detail, contains('1 trusted key'));
      expect(status.activeKeyIds, <String>['owner']);
      expect(status.revokedKeyCount, 0);
      expect(status.wire, '1 active key (owner)');
    });

    test('a key past not_after is counted as revoked', () {
      File('${config.path}/trust.yaml').writeAsStringSync(
        'keys:\n'
        '  - key_id: owner\n'
        '    public_key: '
        '${'ab' * 32}\n'
        '  - key_id: old\n'
        '    public_key: ${'cd' * 32}\n'
        '    not_after: 2020-01-01T00:00:00Z\n',
      );
      final ExtensionTrustStatus status = installer().status;

      expect(status.activeKeyIds, <String>['owner']);
      expect(status.revokedKeyCount, 1);
      expect(status.wire, '1 active key (owner)');
    });

    test('a revoked key is not counted as a trusted key', () {
      File('${config.path}/trust.yaml').writeAsStringSync(
        'keys:\n'
        '  - key_id: owner\n'
        '    public_key: ${'ab' * 32}\n'
        '    status: revoked\n'
        '    revoked_at: 2026-06-01T00:00:00Z\n',
      );
      final ExtensionTrustStatus status = installer().status;

      expect(status.activeKeyIds, isEmpty);
      expect(status.revokedKeyCount, 1);
      expect(status.detail, contains('0 trusted key'));
      expect(status.detail, contains('1 revoked'));
    });

    test('a missing trust file is not configured', () {
      File('${config.path}/trust.yaml').deleteSync();
      final ExtensionTrustStatus status = installer().status;

      expect(status.state, ExtensionTrustState.notConfigured);
      expect(status.detail, contains('no trust file'));
      expect(status.wire, 'none (loaded extensions are rejected)');
    });

    test('an invalid trust file is invalid with a reason', () {
      File('${config.path}/trust.yaml').writeAsStringSync('keys: nope\n');
      final ExtensionTrustStatus status = installer().status;

      expect(status.state, ExtensionTrustState.invalid);
      expect(status.detail, contains('invalid trust file'));
    });

    test('a valid file with no keys is configured but trusts nothing', () {
      File('${config.path}/trust.yaml').writeAsStringSync('keys: []\n');
      final ExtensionTrustStatus status = installer().status;

      expect(status.state, ExtensionTrustState.configured);
      expect(status.detail, contains('no keys'));
    });
  });
}

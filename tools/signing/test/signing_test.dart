// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_signing/signing.dart';
import 'package:test/test.dart';

void main() {
  group('KeyStore', () {
    test('keygen writes a 0600 file on POSIX', () {
      final dir = Directory.systemTemp.createTempSync('signing_keystore');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/signing.key';
      KeyStore(path).save('deadbeef');
      expect(KeyStore(path).load(), 'deadbeef');
      if (Platform.isWindows) return;
      final mode = File(path).statSync().mode & 0x1FF;
      expect(mode, 0x180); // 0o600
    });

    test('load returns null when the file is missing', () {
      final dir = Directory.systemTemp.createTempSync('signing_keystore');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(KeyStore('${dir.path}/absent.key').load(), isNull);
    });
  });

  group('signing CLI', () {
    final packageDir = Directory.current.path;

    Future<ProcessResult> runCli(List<String> args) => Process.run('dart', [
      'run',
      'bin/signing.dart',
      ...args,
    ], workingDirectory: packageDir);

    Future<String> keygen(String keyPath) async {
      final result = await runCli(['keygen', '--out', keyPath]);
      expect(result.exitCode, 0);
      return result.stdout.toString().trim();
    }

    Future<ProcessResult> sign(
      String manifestPath,
      String keyPath,
      String keyId,
    ) => runCli([
      'sign',
      '--manifest',
      manifestPath,
      '--key',
      keyPath,
      '--key-id',
      keyId,
    ]);

    test('--help exits 0', () async {
      final result = await runCli(['--help']);
      expect(result.exitCode, 0);
    });

    test('no args exits 0', () async {
      final result = await runCli([]);
      expect(result.exitCode, 0);
    });

    test('keygen then sign then verify round-trips', () async {
      final dir = Directory.systemTemp.createTempSync('signing_cli');
      addTearDown(() => dir.deleteSync(recursive: true));
      final keyPath = '${dir.path}/signing.key';
      final manifestPath = '${dir.path}/extension.aot.json';
      File(manifestPath).writeAsStringSync('{"id":"weather","version":1}');

      final publicKey = await keygen(keyPath);
      final signResult = await sign(manifestPath, keyPath, 'owner');
      expect(signResult.exitCode, 0);
      final signature = signResult.stdout.toString().trim();

      final written = jsonDecode(File(manifestPath).readAsStringSync()) as Map;
      expect(written['key_id'], 'owner');
      expect(written['signature'], signature);

      final verify = await runCli([
        'verify',
        '--manifest',
        manifestPath,
        '--signature',
        signature,
        '--public-key',
        publicKey,
      ]);
      expect(verify.exitCode, 0);
    });

    test('sign without --key-id exits non-zero with a clear message', () async {
      final dir = Directory.systemTemp.createTempSync('signing_cli');
      addTearDown(() => dir.deleteSync(recursive: true));
      final keyPath = '${dir.path}/signing.key';
      final manifestPath = '${dir.path}/extension.aot.json';
      File(manifestPath).writeAsStringSync('{"id":"weather"}');
      await keygen(keyPath);

      final result = await runCli([
        'sign',
        '--manifest',
        manifestPath,
        '--key',
        keyPath,
      ]);
      expect(result.exitCode, isNot(0));
      expect(result.stderr.toString(), contains('--key-id'));
    });

    test('verify with a tampered manifest exits non-zero', () async {
      final dir = Directory.systemTemp.createTempSync('signing_cli');
      addTearDown(() => dir.deleteSync(recursive: true));
      final keyPath = '${dir.path}/signing.key';
      final manifestPath = '${dir.path}/extension.aot.json';
      File(manifestPath).writeAsStringSync('{"id":"weather","version":1}');

      final publicKey = await keygen(keyPath);
      final signResult = await sign(manifestPath, keyPath, 'owner');
      final signature = signResult.stdout.toString().trim();

      File(manifestPath).writeAsStringSync('{"id":"weather","version":2}');
      final verify = await runCli([
        'verify',
        '--manifest',
        manifestPath,
        '--signature',
        signature,
        '--public-key',
        publicKey,
      ]);
      expect(verify.exitCode, isNot(0));
    });

    test('sign without a key exits non-zero', () async {
      final dir = Directory.systemTemp.createTempSync('signing_cli');
      addTearDown(() => dir.deleteSync(recursive: true));
      final manifestPath = '${dir.path}/extension.aot.json';
      File(manifestPath).writeAsStringSync('{"id":"weather"}');
      final result = await runCli([
        'sign',
        '--manifest',
        manifestPath,
        '--key',
        '${dir.path}/absent.key',
        '--key-id',
        'owner',
      ]);
      expect(result.exitCode, isNot(0));
    });

    test('unknown command exits non-zero', () async {
      final result = await runCli(['frobnicate']);
      expect(result.exitCode, isNot(0));
    });

    group('verify --trust', () {
      test('accepts a good anchor and module', () async {
        final fixture = await _trustFixture(runCli, keygen);
        addTearDown(fixture.dispose);

        final verify = await runCli([
          'verify',
          '--manifest',
          fixture.manifestPath,
          '--trust',
          fixture.trustPath,
        ]);
        expect(verify.exitCode, 0, reason: verify.stderr.toString());
      });

      test('rejects a revoked key', () async {
        final fixture = await _trustFixture(
          runCli,
          keygen,
          notAfter: '2000-01-01T00:00:00Z',
        );
        addTearDown(fixture.dispose);

        final verify = await runCli([
          'verify',
          '--manifest',
          fixture.manifestPath,
          '--trust',
          fixture.trustPath,
        ]);
        expect(verify.exitCode, isNot(0));
        expect(verify.stderr.toString(), contains('revokedKey'));
      });

      test('rejects an unknown key id', () async {
        final fixture = await _trustFixture(
          runCli,
          keygen,
          anchorKeyId: 'someone-else',
        );
        addTearDown(fixture.dispose);

        final verify = await runCli([
          'verify',
          '--manifest',
          fixture.manifestPath,
          '--trust',
          fixture.trustPath,
        ]);
        expect(verify.exitCode, isNot(0));
        expect(verify.stderr.toString(), contains('unknownKey'));
      });

      test('rejects a duplicate key_id with a clean error', () async {
        final fixture = await _trustFixture(runCli, keygen);
        addTearDown(fixture.dispose);
        File(fixture.trustPath).writeAsStringSync(
          'keys:\n'
          '  - key_id: owner\n'
          '    public_key: ${'ab' * 32}\n'
          '  - key_id: owner\n'
          '    public_key: ${'cd' * 32}\n',
        );

        final verify = await runCli([
          'verify',
          '--manifest',
          fixture.manifestPath,
          '--trust',
          fixture.trustPath,
        ]);
        expect(verify.exitCode, isNot(0));
        final stderr = verify.stderr.toString();
        expect(stderr, contains('verify: invalid trust anchor'));
        expect(stderr, contains('duplicate key_id'));
        expect(stderr, isNot(contains('Unhandled exception')));
      });

      test('rejects a non-hex public key with a clean error', () async {
        final fixture = await _trustFixture(runCli, keygen);
        addTearDown(fixture.dispose);
        File(fixture.trustPath).writeAsStringSync(
          'keys:\n'
          '  - key_id: owner\n'
          '    public_key: not-hex\n',
        );

        final verify = await runCli([
          'verify',
          '--manifest',
          fixture.manifestPath,
          '--trust',
          fixture.trustPath,
        ]);
        expect(verify.exitCode, isNot(0));
        final stderr = verify.stderr.toString();
        expect(stderr, contains('verify: invalid trust anchor'));
        expect(stderr, contains('not hex'));
        expect(stderr, isNot(contains('Unhandled exception')));
      });

      test('rejects a public key that is not 32 bytes', () async {
        final fixture = await _trustFixture(runCli, keygen);
        addTearDown(fixture.dispose);
        File(fixture.trustPath).writeAsStringSync(
          'keys:\n'
          '  - key_id: owner\n'
          '    public_key: abcd\n',
        );

        final verify = await runCli([
          'verify',
          '--manifest',
          fixture.manifestPath,
          '--trust',
          fixture.trustPath,
        ]);
        expect(verify.exitCode, isNot(0));
        final stderr = verify.stderr.toString();
        expect(stderr, contains('verify: invalid trust anchor'));
        expect(stderr, contains('not 32 bytes'));
        expect(stderr, isNot(contains('Unhandled exception')));
      });
    });
  });
}

Future<({String manifestPath, String trustPath, void Function() dispose})>
_trustFixture(
  Future<ProcessResult> Function(List<String>) runCli,
  Future<String> Function(String) keygen, {
  String signKeyId = 'owner',
  String? anchorKeyId,
  String? notAfter,
}) async {
  final dir = Directory.systemTemp.createTempSync('signing_trust');
  final keyPath = '${dir.path}/signing.key';
  final moduleBytes = <int>[0x10, 0x20, 0x30, 0x40];
  final modulePath = '${dir.path}/weather.aot';
  final manifestPath = '$modulePath.json';
  File(modulePath).writeAsBytesSync(moduleBytes);
  File(manifestPath).writeAsStringSync(
    jsonEncode(<String, Object?>{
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
      'sha256': sha256Hex(moduleBytes),
    }),
  );

  final publicKey = await keygen(keyPath);
  final sign = await runCli([
    'sign',
    '--manifest',
    manifestPath,
    '--key',
    keyPath,
    '--key-id',
    signKeyId,
  ]);
  expect(sign.exitCode, 0, reason: sign.stderr.toString());

  final trust = StringBuffer()
    ..writeln('keys:')
    ..writeln('  - key_id: ${anchorKeyId ?? signKeyId}')
    ..writeln('    public_key: $publicKey');
  if (notAfter != null) {
    trust.writeln('    not_after: $notAfter');
  }
  final trustPath = '${dir.path}/trust.yaml';
  File(trustPath).writeAsStringSync(trust.toString());

  return (
    manifestPath: manifestPath,
    trustPath: trustPath,
    dispose: () => dir.deleteSync(recursive: true),
  );
}

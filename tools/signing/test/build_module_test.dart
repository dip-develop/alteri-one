// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_signing/signing.dart';
import 'package:test/test.dart';

typedef Fixture = ({
  Directory dir,
  String modulePath,
  String specPath,
  String keyPath,
  String trustPath,
  String publicKey,
  void Function() dispose,
});

void main() {
  group('build-module', () {
    final packageDir = Directory.current.path;

    Future<ProcessResult> runCli(List<String> args) => Process.run('dart', [
      'run',
      'bin/signing.dart',
      ...args,
    ], workingDirectory: packageDir);

    final moduleBytes = <int>[0x10, 0x20, 0x30, 0x40];

    Map<String, Object?> spec() => <String, Object?>{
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
    };

    Future<Fixture> fixture({
      String anchorKeyId = 'owner',
      String? notAfter,
      Map<String, Object?>? specJson,
    }) async {
      final dir = Directory.systemTemp.createTempSync('signing_build_module');
      final modulePath = '${dir.path}/weather.aot';
      File(modulePath).writeAsBytesSync(moduleBytes);
      final specPath = '${dir.path}/weather.spec.json';
      File(specPath).writeAsStringSync(jsonEncode(specJson ?? spec()));

      final signer = ExtensionSigner();
      final pair = await signer.generateKeyPair();
      final keyPath = '${dir.path}/signing.key';
      KeyStore(keyPath).save(pair.privateKey);

      final trust = StringBuffer()
        ..writeln('keys:')
        ..writeln('  - key_id: $anchorKeyId')
        ..writeln('    public_key: ${pair.publicKey}');
      if (notAfter != null) {
        trust.writeln('    not_after: $notAfter');
      }
      final trustPath = '${dir.path}/trust.yaml';
      File(trustPath).writeAsStringSync(trust.toString());

      return (
        dir: dir,
        modulePath: modulePath,
        specPath: specPath,
        keyPath: keyPath,
        trustPath: trustPath,
        publicKey: pair.publicKey,
        dispose: () => dir.deleteSync(recursive: true),
      );
    }

    Future<ProcessResult> build(
      Fixture fixture, {
      String? module,
      String? spec,
      String? keyId,
      String? key,
      String? trust,
      String? out,
    }) => runCli([
      'build-module',
      '--module',
      module ?? fixture.modulePath,
      '--spec',
      spec ?? fixture.specPath,
      '--key-id',
      keyId ?? 'owner',
      '--key',
      key ?? fixture.keyPath,
      '--trust',
      trust ?? fixture.trustPath,
      if (out != null) ...['--out', out],
    ]);

    void expectNoOutput(String outPath) {
      expect(File(outPath).existsSync(), isFalse);
      expect(File('$outPath.tmp').existsSync(), isFalse);
    }

    test('writes a sidecar that verify --trust accepts', () async {
      final f = await fixture();
      addTearDown(f.dispose);
      final outPath = '${f.modulePath}.json';

      final result = await build(f);
      expect(result.exitCode, 0, reason: result.stderr.toString());

      final sidecar =
          jsonDecode(File(outPath).readAsStringSync()) as Map<String, Object?>;
      expect(sidecar['sha256'], sha256Hex(moduleBytes));
      expect(sidecar['key_id'], 'owner');

      final verify = await runCli([
        'verify',
        '--manifest',
        outPath,
        '--trust',
        f.trustPath,
      ]);
      expect(verify.exitCode, 0, reason: verify.stderr.toString());
    });

    test('honours --out', () async {
      final f = await fixture();
      addTearDown(f.dispose);
      final outPath = '${f.dir.path}/custom.json';

      final result = await build(f, out: outPath);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(File(outPath).existsSync(), isTrue);
      expectNoOutput('${f.modulePath}.json');
    });

    test('an unknown key id exits 5 and writes nothing', () async {
      final f = await fixture(anchorKeyId: 'someone-else');
      addTearDown(f.dispose);
      final outPath = '${f.modulePath}.json';

      final result = await build(f);
      expect(result.exitCode, 5, reason: result.stderr.toString());
      expect(
        result.stderr.toString(),
        contains('unknownKey: key id "owner" is not in the trust anchor'),
      );
      expectNoOutput(outPath);
    });

    test('a revoked key exits 5 and writes nothing', () async {
      final f = await fixture(notAfter: '2000-01-01T00:00:00Z');
      addTearDown(f.dispose);
      final outPath = '${f.modulePath}.json';

      final result = await build(f);
      expect(result.exitCode, 5, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('revokedKey'));
      expectNoOutput(outPath);
    });

    test('a missing key file exits 1 and writes nothing', () async {
      final f = await fixture();
      addTearDown(f.dispose);
      final outPath = '${f.modulePath}.json';

      final result = await build(f, key: '${f.dir.path}/absent.key');
      expect(result.exitCode, 1, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('no private key'));
      expectNoOutput(outPath);
    });

    test(
      'a wrong private key for a trusted id exits 5 and writes nothing',
      () async {
        final f = await fixture();
        addTearDown(f.dispose);
        final wrongPair = await ExtensionSigner().generateKeyPair();
        final wrongKeyPath = '${f.dir.path}/wrong.key';
        KeyStore(wrongKeyPath).save(wrongPair.privateKey);
        final outPath = '${f.modulePath}.json';

        final result = await build(f, key: wrongKeyPath);
        expect(result.exitCode, 5, reason: result.stderr.toString());
        expect(result.stderr.toString(), contains('inconsistentKey'));
        expectNoOutput(outPath);
      },
    );

    test('a spec that is not a JSON object exits 1', () async {
      final f = await fixture();
      addTearDown(f.dispose);
      File(f.specPath).writeAsStringSync('[]');

      final result = await build(f);
      expect(result.exitCode, 1, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('not a JSON object'));
      expectNoOutput('${f.modulePath}.json');
    });

    test('an unreadable spec exits 1', () async {
      final f = await fixture();
      addTearDown(f.dispose);

      final result = await build(f, spec: '${f.dir.path}/absent.json');
      expect(result.exitCode, 1, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('cannot read spec'));
      expectNoOutput('${f.modulePath}.json');
    });

    test('a malformed spec field exits 1 via schema validation', () async {
      final invalid = spec()..['version'] = 42;
      final f = await fixture(specJson: invalid);
      addTearDown(f.dispose);

      final result = await build(f);
      expect(result.exitCode, 1, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('invalid manifest'));
      expectNoOutput('${f.modulePath}.json');
    });

    test('missing --spec exits 2', () async {
      final f = await fixture();
      addTearDown(f.dispose);

      final result = await runCli([
        'build-module',
        '--module',
        f.modulePath,
        '--key-id',
        'owner',
        '--key',
        f.keyPath,
        '--trust',
        f.trustPath,
      ]);
      expect(result.exitCode, 2, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('--spec'));
    });

    test('missing --module exits 2', () async {
      final f = await fixture();
      addTearDown(f.dispose);

      final result = await runCli([
        'build-module',
        '--spec',
        f.specPath,
        '--key-id',
        'owner',
        '--key',
        f.keyPath,
        '--trust',
        f.trustPath,
      ]);
      expect(result.exitCode, 2, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('--module'));
    });

    test('missing --key-id exits 2', () async {
      final f = await fixture();
      addTearDown(f.dispose);

      final result = await runCli([
        'build-module',
        '--module',
        f.modulePath,
        '--spec',
        f.specPath,
        '--key',
        f.keyPath,
        '--trust',
        f.trustPath,
      ]);
      expect(result.exitCode, 2, reason: result.stderr.toString());
      expect(result.stderr.toString(), contains('--key-id'));
    });
  });
}

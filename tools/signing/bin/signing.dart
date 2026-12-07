// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_signing/signing.dart';

const _usage = '''
Usage: signing <command> [options]

Commands:
  keygen        Generate an Ed25519 key pair and store the private key (0600)
  sign          Bind a key id, sign a manifest JSON file, and write it back
  verify        Verify a manifest signature with a trust anchor or public key
  build-module  Hash a compiled module and write a verified, signed sidecar

Options:
  keygen [--out <path>]
      Write the private key to <path> (default: <config>/signing.key).
      The public key is printed to stdout.
  sign --manifest <file> --key-id <id> [--key <path>]
      Set the manifest key_id, sign the canonical JSON of <file> with the
      private key in <path> (default: <config>/signing.key), write the signed
      manifest back, and print the signature as hex. The key id is part of the
      signed payload, so it is required.
  verify --manifest <file> [--signature <hex>] [--trust <path> | --public-key <hex> | --key <path>]
      Verify the signature of <file>. With --trust, parse the trust anchor at
      <path> (default: <config>/trust.yaml) and check the key id, the key's
      not_after, the sidecar module's sha256, and the signature. Without
      --trust, verify --signature with the public key. Exits 0 when valid,
      non-zero otherwise.
  build-module --module <file> --spec <file> --key-id <id> [--key <path>] [--trust <path>] [--out <path>]
      Read the spec JSON, hash the module, sign the manifest, and write the
      verified sidecar to <module>.json (or --out). Exits 0 when written,
      2 for a missing required option, 5 for an unknown, revoked or
      inconsistent key, and 1 otherwise.
  --help     Show this help message and exit
''';

Future<int> _run(List<String> args) async {
  if (args.isEmpty || args.first == '--help' || args.first == '-h') {
    stdout.write(_usage);
    return 0;
  }

  final command = args.first;
  final options = _parseOptions(args.skip(1));
  switch (command) {
    case 'keygen':
      return await _keygen(options);
    case 'sign':
      return await _sign(options);
    case 'verify':
      return await _verify(options);
    case 'build-module':
      return await _buildModule(options);
    default:
      stderr.write(_usage);
      return 1;
  }
}

Future<int> _keygen(Map<String, String> options) async {
  final signer = ExtensionSigner();
  final pair = await signer.generateKeyPair();
  final path = options['out'] ?? _defaultKeyPath();
  KeyStore(path).save(pair.privateKey);
  stdout.writeln(pair.publicKey);
  return 0;
}

Future<int> _sign(Map<String, String> options) async {
  final manifestPath = options['manifest'];
  if (manifestPath == null) {
    stderr.writeln('sign: --manifest <file> is required');
    return 1;
  }
  final keyId = options['key-id'];
  if (keyId == null || keyId.isEmpty) {
    stderr.writeln(
      'sign: --key-id <id> is required; the key id is part of the signed '
      'manifest',
    );
    return 1;
  }
  final manifest = _readManifest(manifestPath);
  final keyPath = options['key'] ?? _defaultKeyPath();
  final privateKey = KeyStore(keyPath).load();
  if (privateKey == null) {
    stderr.writeln('sign: no private key at $keyPath (run keygen first)');
    return 1;
  }
  manifest['key_id'] = keyId;
  final signature = await ExtensionSigner().sign(
    manifest,
    privateKey: privateKey,
  );
  manifest['signature'] = signature;
  File(manifestPath).writeAsStringSync('${jsonEncode(manifest)}\n');
  stdout.writeln(signature);
  return 0;
}

Future<int> _verify(Map<String, String> options) async {
  final manifestPath = options['manifest'];
  if (manifestPath == null) {
    stderr.writeln('verify: --manifest <file> is required');
    return 1;
  }
  final trustOption = options['trust'];
  if (trustOption != null) {
    return await _verifyWithTrust(options, manifestPath, trustOption);
  }
  final signatureHex = options['signature'];
  if (signatureHex == null) {
    stderr.writeln('verify: --signature <hex> required without --trust');
    return 1;
  }
  final publicKey = await _resolvePublicKey(options);
  if (publicKey == null) {
    stderr.writeln('verify: --public-key <hex> or --key <path> required');
    return 1;
  }
  final manifest = _readManifest(manifestPath);
  final List<int> signature;
  try {
    signature = decodeHex(signatureHex);
  } on FormatException catch (error) {
    stderr.writeln('verify: --signature is not hex: ${error.message}');
    return 1;
  }
  final valid = await ExtensionSigner().verify(
    manifest,
    signature,
    publicKey: publicKey,
  );
  stdout.writeln(valid ? 'valid' : 'invalid');
  return valid ? 0 : 1;
}

Future<int> _verifyWithTrust(
  Map<String, String> options,
  String manifestPath,
  String trustOption,
) async {
  final manifest = _readManifest(manifestPath);
  final signatureHex = options['signature'];
  if (signatureHex != null) {
    manifest['signature'] = signatureHex;
  }
  if (manifest['signature'] is! String) {
    stderr.writeln(
      'verify: the manifest has no signature and --signature was not given',
    );
    return 1;
  }
  if (!manifestPath.endsWith('.json')) {
    stderr.writeln(
      'verify: the manifest path must end with .json: $manifestPath',
    );
    return 1;
  }
  final modulePath = manifestPath.substring(0, manifestPath.length - 5);
  final moduleFile = File(modulePath);
  if (!moduleFile.existsSync()) {
    stderr.writeln(
      'verify: sidecar module not found at $modulePath '
      '(the manifest is <module>.json)',
    );
    return 1;
  }
  final trustPath = trustOption.isEmpty ? _defaultTrustPath() : trustOption;
  final TrustAnchor anchor;
  try {
    anchor = readTrustAnchor(trustPath);
  } on FileSystemException catch (error) {
    stderr.writeln('verify: cannot read trust anchor: ${error.message}');
    return 1;
  } on FormatException catch (error) {
    stderr.writeln('verify: invalid trust anchor: ${error.message}');
    return 1;
  }
  try {
    await ExtensionVerifier(
      anchor: anchor,
    ).verify(manifestJson: manifest, moduleBytes: moduleFile.readAsBytesSync());
  } on VerificationFailure catch (failure) {
    stderr.writeln('verify: ${failure.reason.name}: ${failure.message}');
    return 1;
  }
  stdout.writeln('valid');
  return 0;
}

Future<int> _buildModule(Map<String, String> options) async {
  final modulePath = options['module'];
  final specPath = options['spec'];
  final keyId = options['key-id'];
  if (modulePath == null || modulePath.isEmpty) {
    stderr.writeln('build-module: --module <file> is required');
    return 2;
  }
  if (specPath == null || specPath.isEmpty) {
    stderr.writeln('build-module: --spec <file> is required');
    return 2;
  }
  if (keyId == null || keyId.isEmpty) {
    stderr.writeln('build-module: --key-id <id> is required');
    return 2;
  }

  final Map<String, Object?> manifest;
  try {
    manifest = _readManifest(specPath);
  } on FileSystemException catch (error) {
    stderr.writeln('build-module: cannot read spec: ${error.message}');
    return 1;
  } on FormatException catch (error) {
    stderr.writeln('build-module: invalid spec: ${error.message}');
    return 1;
  }

  final List<int> moduleBytes;
  try {
    moduleBytes = File(modulePath).readAsBytesSync();
  } on FileSystemException catch (error) {
    stderr.writeln('build-module: cannot read module: ${error.message}');
    return 1;
  }
  manifest['sha256'] = sha256Hex(moduleBytes);

  final TrustAnchor anchor;
  try {
    anchor = readTrustAnchor(options['trust'] ?? _defaultTrustPath());
  } on FileSystemException catch (error) {
    stderr.writeln('build-module: cannot read trust anchor: ${error.message}');
    return 1;
  } on FormatException catch (error) {
    stderr.writeln('build-module: invalid trust anchor: ${error.message}');
    return 1;
  }
  final trusted = anchor.lookup(keyId);
  if (trusted == null) {
    stderr.writeln('unknownKey: key id "$keyId" is not in the trust anchor');
    return 5;
  }
  final notAfter = trusted.notAfter;
  if (notAfter != null && notAfter.isBefore(DateTime.now())) {
    stderr.writeln(
      'revokedKey: key id "$keyId" expired at ${notAfter.toIso8601String()}',
    );
    return 5;
  }

  final keyPath = options['key'] ?? _defaultKeyPath();
  final privateKey = KeyStore(keyPath).load();
  if (privateKey == null) {
    stderr.writeln(
      'build-module: no private key at $keyPath (run keygen first)',
    );
    return 1;
  }

  manifest['key_id'] = keyId;
  final String signature;
  try {
    signature = await ExtensionSigner().sign(manifest, privateKey: privateKey);
  } on FormatException catch (error) {
    stderr.writeln('build-module: invalid private key: ${error.message}');
    return 1;
  }
  manifest['signature'] = signature;

  final consistent = await ExtensionSigner().verify(
    manifest,
    decodeHex(signature),
    publicKey: trusted.publicKey,
  );
  if (!consistent) {
    stderr.writeln(
      'inconsistentKey: the private key does not match key id "$keyId"',
    );
    return 5;
  }

  final errors = await ExtensionManifest.$schema.validate(manifest);
  if (errors.isNotEmpty) {
    final details = errors.map((error) => error.toErrorString()).join('; ');
    stderr.writeln('build-module: invalid manifest: $details');
    return 1;
  }

  final outOption = options['out'];
  final outPath = (outOption == null || outOption.isEmpty)
      ? '$modulePath.json'
      : outOption;
  final tempPath = '$outPath.tmp';
  try {
    File(tempPath).writeAsStringSync('${jsonEncode(manifest)}\n', flush: true);
    File(tempPath).renameSync(outPath);
  } on FileSystemException catch (error) {
    if (File(tempPath).existsSync()) {
      File(tempPath).deleteSync();
    }
    stderr.writeln('build-module: cannot write $outPath: ${error.message}');
    return 1;
  }
  stdout.writeln(outPath);
  return 0;
}

Future<String?> _resolvePublicKey(Map<String, String> options) async {
  final direct = options['public-key'];
  if (direct != null) return direct;
  final keyPath = options['key'];
  if (keyPath == null) return null;
  final privateKey = KeyStore(keyPath).load();
  if (privateKey == null) return null;
  return await ExtensionSigner().publicKeyFromPrivateKey(privateKey);
}

Map<String, Object?> _readManifest(String path) {
  final decoded = jsonDecode(File(path).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw FormatException('manifest is not a JSON object: $path');
  }
  return decoded;
}

String _defaultKeyPath() => '${_configDir()}/signing.key';

String _defaultTrustPath() => '${_configDir()}/trust.yaml';

String _configDir() {
  final home = Platform.environment['ALTERIONE_HOME'];
  final root = (home != null && home.isNotEmpty)
      ? home
      : Platform.environment['HOME'];
  if (root == null || root.isEmpty) {
    throw StateError(
      'set ALTERIONE_HOME or HOME to locate the signing configuration',
    );
  }
  final base = root.endsWith('/') ? root.substring(0, root.length - 1) : root;
  return '$base/.config/alterione';
}

Map<String, String> _parseOptions(Iterable<String> args) {
  final options = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final arg = args.elementAt(i);
    if (!arg.startsWith('--')) continue;
    final body = arg.substring(2);
    final eq = body.indexOf('=');
    if (eq >= 0) {
      options[body.substring(0, eq)] = body.substring(eq + 1);
    } else if (i + 1 < args.length && !args.elementAt(i + 1).startsWith('--')) {
      options[body] = args.elementAt(++i);
    } else {
      options[body] = '';
    }
  }
  return options;
}

Future<void> main(List<String> args) async {
  exitCode = await _run(args);
}

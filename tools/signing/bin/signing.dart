// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_signing/signing.dart';
import 'package:yaml/yaml.dart';

const _usage = '''
Usage: signing <command> [options]

Commands:
  keygen     Generate an Ed25519 key pair and store the private key (0600)
  sign       Bind a key id, sign a manifest JSON file, and write it back
  verify     Verify a manifest signature with a trust anchor or public key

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
    anchor = _readTrustAnchor(trustPath);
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

TrustAnchor _readTrustAnchor(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    throw FileSystemException('trust anchor not found', path);
  }
  final Object? decoded;
  try {
    decoded = loadYaml(file.readAsStringSync());
  } on YamlException catch (error) {
    throw FormatException('invalid trust YAML: ${error.message}');
  }
  if (decoded is! Map) {
    throw FormatException('trust anchor is not a YAML map: $path');
  }
  final anchor = TrustAnchor.fromJson(Map<String, Object?>.from(decoded));
  final seen = <String>{};
  for (final key in anchor.keys) {
    if (!seen.add(key.keyId)) {
      throw FormatException('duplicate key_id "${key.keyId}"');
    }
    final List<int> publicKey;
    try {
      publicKey = decodeHex(key.publicKey);
    } on FormatException {
      throw FormatException(
        'key_id "${key.keyId}" has a public_key that is not hex',
      );
    }
    if (publicKey.length != 32) {
      throw FormatException('key_id "${key.keyId}" public_key is not 32 bytes');
    }
  }
  return anchor;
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

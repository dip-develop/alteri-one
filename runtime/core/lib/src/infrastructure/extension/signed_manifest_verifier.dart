// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The signing-backed [ManifestVerifier] for loaded extensions
/// (docs/spec/extensions.md, section 11.4; ADR-0044).
///
/// A module `weather.aot` has a sidecar manifest `weather.aot.json`. The
/// verifier reads the sidecar, reads the module bytes, and delegates to
/// [ExtensionVerifier], which checks the key id, the trust anchor, `not_after`,
/// the module SHA-256, and the Ed25519 signature over the canonical manifest
/// JSON (docs/security/signing.md).
///
/// Every failure — missing module, missing sidecar, unreadable file, bad JSON,
/// or a [VerificationFailure] — is mapped to [ExtensionRejected] with a reason
/// that names the cause, so the transport never registers routes for a module
/// that did not verify.
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';

import '../../domain/ports/extension_transport.dart';
import '../../domain/ports/manifest_verifier.dart';

/// Verifies a module against its sidecar manifest and a trust anchor.
final class SignedManifestVerifier implements ManifestVerifier {
  /// Creates the verifier over [verifier], which owns the trust anchor and the
  /// fixed check order.
  new({required this.verifier});

  /// The signing verifier this adapter reads the sidecar for.
  final ExtensionVerifier verifier;

  /// The sidecar suffix: `weather.aot` -> `weather.aot.json`.
  static const String sidecarSuffix = '.json';

  @override
  Future<ExtensionManifest> verify(Uri module) async {
    final String modulePath = module.toFilePath();
    final File moduleFile = File(modulePath);
    if (!moduleFile.existsSync()) {
      throw ExtensionRejected('extension module not found: $modulePath');
    }
    final String sidecarPath = '$modulePath$sidecarSuffix';
    final File sidecar = File(sidecarPath);
    if (!sidecar.existsSync()) {
      throw ExtensionRejected('missing sidecar manifest: $sidecarPath');
    }

    final Map<String, Object?> manifestJson;
    try {
      final Object? decoded = jsonDecode(sidecar.readAsStringSync());
      if (decoded is! Map<String, Object?>) {
        throw const FormatException('sidecar manifest is not a JSON object');
      }
      manifestJson = decoded;
    } on FormatException catch (error) {
      throw ExtensionRejected(
        'sidecar manifest is not valid JSON ($sidecarPath): ${error.message}',
      );
    } on FileSystemException catch (error) {
      throw ExtensionRejected(
        'cannot read sidecar manifest ($sidecarPath): ${error.message}',
      );
    }

    final List<int> moduleBytes;
    try {
      moduleBytes = moduleFile.readAsBytesSync();
    } on FileSystemException catch (error) {
      throw ExtensionRejected(
        'cannot read extension module ($modulePath): ${error.message}',
      );
    }

    try {
      return await verifier.verify(
        manifestJson: manifestJson,
        moduleBytes: moduleBytes,
      );
    } on VerificationFailure catch (failure) {
      throw ExtensionRejected(
        '${failure.reason.name} ($sidecarPath): ${failure.message}',
      );
    } on FormatException catch (error) {
      throw ExtensionRejected(
        'invalid manifest ($sidecarPath): ${error.message}',
      );
    } on FileSystemException catch (error) {
      throw ExtensionRejected(
        'cannot read extension module ($modulePath): ${error.message}',
      );
    }
  }
}

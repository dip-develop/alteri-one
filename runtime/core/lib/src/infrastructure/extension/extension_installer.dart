// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Installs the runtime extension trust: the verifier, the owner-approval
/// reader, and the startup scan of signed modules
/// (docs/spec/extensions.md, section 11.4; issue #220).
///
/// The installer is the composition root's one place that knows
/// `<config>/trust.yaml`, `<config>/extensions/<id>.yaml`, and
/// `<data>/extensions/*.json`. It builds the real [ManifestVerifier] and
/// [ApprovalReader] the daemon registers before the first `ExtensionsBloc`, and
/// it scans the data directory for sidecar/module pairs. A pair that does not
/// verify is skipped and recorded; it is never handed to the bloc.
///
/// Nothing here throws at startup for a missing or invalid trust file: the
/// verifier trusts nothing and [status] names the reason for `doctor`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';

import '../../application/host_api.dart';
import '../../domain/ports/extension_transport.dart';
import '../../domain/ports/manifest_verifier.dart';
import 'approval_loader.dart';
import 'signed_manifest_verifier.dart';
import 'trust_anchor_loader.dart';

/// The state of the trust configuration behind an [ExtensionInstaller].
enum ExtensionTrustState {
  /// A valid `trust.yaml` was read and at least one key is trusted.
  configured('configured'),

  /// No `trust.yaml` exists; the verifier trusts nothing (fail closed).
  notConfigured('not configured'),

  /// `trust.yaml` exists but is invalid; the verifier trusts nothing.
  invalid('invalid');

  const new(this.wire);

  /// The secret-free state name for `doctor` and logs.
  final String wire;
}

/// A one-line, secret-free description of the extension trust configuration.
///
/// Batch 6 prints this through `Daemon`; it never contains a key value, only a
/// count or the [detail] reason the loader recorded.
final class ExtensionTrustStatus {
  /// Creates a status with a [state] and a secret-free [detail].
  const new({
    required this.state,
    required this.detail,
    this.activeKeyIds = const <String>[],
    this.revokedKeyCount = 0,
  });

  /// The trust configuration state.
  final ExtensionTrustState state;

  /// A human-readable, secret-free explanation.
  final String detail;

  /// The `key_id`s of the keys still trusted at startup; never key material.
  final List<String> activeKeyIds;

  /// The number of keys past their `not_after` and therefore revoked.
  final int revokedKeyCount;

  /// The one-line status `daemon` prints at startup, ids and counts only.
  ///
  /// An anchor with no active key (absent, invalid, empty, or all revoked)
  /// reports that loaded extensions are rejected, so the line never implies
  /// that an extension can still load.
  String get wire {
    if (activeKeyIds.isEmpty) {
      if (state == ExtensionTrustState.invalid) return 'invalid ($detail)';
      return 'none (loaded extensions are rejected)';
    }
    final label = activeKeyIds.length == 1
        ? '1 active key'
        : '${activeKeyIds.length} active keys';
    return '$label (${activeKeyIds.join(', ')})';
  }

  @override
  String toString() => '${state.wire}: $detail';
}

/// Builds the extension signing/approval infrastructure and scans for modules.
final class ExtensionInstaller {
  /// Creates the installer over the configuration and data directories.
  ///
  /// [configDir] holds `trust.yaml` and the owner approval files under
  /// `extensions/`; [dataExtensionsDir] is `<data>/extensions`, where signed
  /// `*.aot`/`*.json` pairs live. Reading the trust file here never throws, so
  /// a missing or invalid file leaves a fail-closed verifier and an invalid or
  /// not-configured [status].
  new({required this.configDir, required this.dataExtensionsDir})
    : _loader = TrustAnchorLoader(configDir: configDir),
      approvals = ApprovalLoader(
        Directory(_join(configDir.path, 'extensions')),
      ) {
    final TrustAnchor anchor = _loader.load();
    verifier = SignedManifestVerifier(
      verifier: ExtensionVerifier(anchor: anchor),
    );
    _status = _statusFor(anchor);
  }

  /// The configuration directory (`<config>`).
  final Directory configDir;

  /// The data directory the signed modules are scanned from (`<data>/extensions`).
  final Directory dataExtensionsDir;

  /// The real signing-backed verifier for a module's sidecar manifest.
  late final ManifestVerifier verifier;

  /// Reads the owner approval of a loaded extension from
  /// `<config>/extensions/<id>.yaml`.
  final ApprovalReader approvals;

  final TrustAnchorLoader _loader;
  final List<({String id, String reason})> _rejected =
      <({String id, String reason})>[];
  late final ExtensionTrustStatus _status;

  /// The pairs [install] skipped, with the reason each was rejected.
  ///
  /// Empty until [install] runs. [id] is the sidecar's declared id when it can
  /// be read, otherwise the module file name; it is display-only and never
  /// confers trust, and it never contains key material.
  List<({String id, String reason})> get rejected =>
      List<({String id, String reason})>.unmodifiable(_rejected);

  /// The trust configuration state, secret-free, for `doctor`.
  ExtensionTrustStatus get status => _status;

  /// The path `<config>/trust.yaml` the status was read from.
  String get trustFilePath => _join(configDir.path, 'trust.yaml');

  /// Scans `<data>/extensions/*.json` for sidecar/module pairs.
  ///
  /// For each sidecar `<module>.json`, the module file must exist next to it,
  /// and the manifest must verify against the trust anchor. The returned ids
  /// come from the verified manifest, never from the file name; the list is
  /// sorted by id. A pair that fails is skipped and recorded in [rejected], so
  /// it is never served.
  Future<List<({String id, Uri uri})>> install() async {
    _rejected.clear();
    final List<({String id, Uri uri})> modules = <({String id, Uri uri})>[];
    if (!dataExtensionsDir.existsSync()) return modules;

    final List<File> sidecars =
        dataExtensionsDir
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.json'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

    for (final File sidecar in sidecars) {
      final String modulePath = sidecar.path.substring(
        0,
        sidecar.path.length - '.json'.length,
      );
      final File module = File(modulePath);
      if (!module.existsSync()) {
        _rejected.add((
          id: _displayId(sidecar, modulePath),
          reason: 'sidecar has no module at $modulePath',
        ));
        continue;
      }
      try {
        final ExtensionManifest manifest = await verifier.verify(module.uri);
        // An absolute URI is required: a relative `<data>` path would make
        // `Isolate.spawnUri` resolve the module against the host binary's
        // directory (for example `build/bundle/bin/`) instead of `<data>`.
        modules.add((id: manifest.id, uri: module.absolute.uri));
      } on ExtensionRejected catch (error) {
        _rejected.add((
          id: _displayId(sidecar, modulePath),
          reason: error.reason,
        ));
      } on Object catch (error) {
        _rejected.add((id: _displayId(sidecar, modulePath), reason: '$error'));
      }
    }

    modules.sort((a, b) => a.id.compareTo(b.id));
    return modules;
  }

  ExtensionTrustStatus _statusFor(TrustAnchor anchor) {
    final now = DateTime.now().toUtc();
    final List<String> active = <String>[];
    var revoked = 0;
    for (final TrustedKey key in anchor.keys) {
      final DateTime? notAfter = key.notAfter;
      // A key past `not_after` is revoked; the installer keeps it in the anchor
      // only so the verifier can report `revokedKey` instead of `unknownKey`.
      if (notAfter != null && !notAfter.isAfter(now)) {
        revoked++;
      } else {
        active.add(key.keyId);
      }
    }
    if (_loader.reason != null && anchor.keys.isEmpty) {
      final missing = !File(trustFilePath).existsSync();
      return ExtensionTrustStatus(
        state: missing
            ? ExtensionTrustState.notConfigured
            : ExtensionTrustState.invalid,
        detail: _loader.reason!,
      );
    }
    if (anchor.keys.isEmpty) {
      return const ExtensionTrustStatus(
        state: ExtensionTrustState.configured,
        detail: 'trust anchor has no keys',
      );
    }
    return ExtensionTrustStatus(
      state: ExtensionTrustState.configured,
      detail: '${active.length} trusted key(s), $revoked revoked',
      activeKeyIds: active,
      revokedKeyCount: revoked,
    );
  }

  /// The best-effort label for a rejected pair: the sidecar's declared `id`
  /// when it parses, else the module file name.
  ///
  /// The id is display-only — the pair failed verification, so this value
  /// carries no trust — and lets `doctor` name the module the owner expected
  /// instead of an opaque path.
  static String _displayId(File sidecar, String modulePath) {
    try {
      final Object? decoded = jsonDecode(sidecar.readAsStringSync());
      if (decoded is Map) {
        final Object? id = decoded['id'];
        if (id is String && id.isNotEmpty) return id;
      }
    } on Object {
      // An unreadable or non-JSON sidecar still needs a label; fall through.
    }
    return modulePath.split(Platform.pathSeparator).last;
  }

  static String _join(String a, String b) {
    final separator = Platform.pathSeparator;
    final base = a.endsWith(separator) ? a.substring(0, a.length - 1) : a;
    return '$base$separator$b';
  }
}

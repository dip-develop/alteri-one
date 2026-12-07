// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';

import 'agent_fakes.dart';

/// A [LoadedExtension] whose behaviour is supplied by the test.
final class FakeLoadedExtension implements LoadedExtension {
  new({
    required this.manifest,
    required this.events,
    this.callResult,
    this.memoryBackend,
    Future<Object?> Function(String tool, Map<String, Object?> input)? onCall,
    // The named parameter is public, so it is not an initializing formal.
    // ignore: prefer_initializing_formals
  }) : _onCall = onCall;

  @override
  final ExtensionManifest manifest;

  @override
  final Stream<AgentEvent> events;

  @override
  final MemoryBackendHandle? memoryBackend;

  final Object? callResult;
  final Future<Object?> Function(String tool, Map<String, Object?> input)?
  _onCall;

  int drainCount = 0;
  int killCount = 0;

  /// How many times [attachHostGrant] was called.
  int attachHostGrantCalls = 0;

  /// The grant attached by [attachHostGrant], or `null` when none was attached
  /// (an empty-set grant is `{}`, not `null`).
  Set<String>? attachedHostGrant;

  @override
  Future<Object?> call(
    String tool,
    Map<String, Object?> input,
    CancelToken cancel,
  ) async => _onCall?.call(tool, input) ?? callResult;

  @override
  Future<void> drain(Duration timeout) async => drainCount++;

  @override
  Future<void> kill() async => killCount++;

  @override
  void attachHostGrant(Set<String>? permissions) {
    attachHostGrantCalls++;
    attachedHostGrant = permissions;
  }
}

/// A [ExtensionTransport] that returns preset [LoadedExtension]s by uri, or a
/// single preset for any uri, and can throw a preset error.
final class FakeExtensionTransport implements ExtensionTransport {
  new({this.loaded, this.error, Map<Uri, LoadedExtension>? byUri, this.gate})
    : _byUri = byUri ?? const {};

  final LoadedExtension? loaded;
  final Object? error;
  final Map<Uri, LoadedExtension> _byUri;

  /// An optional barrier a spawn awaits before returning, so a test can hold a
  /// spawn in flight and queue a second event against the same id.
  final Future<void> Function()? gate;

  final List<Uri> spawnCalls = [];

  /// The `configBlocks` each spawn received, in order, so a test can assert
  /// `useConfigBlocks` reached the transport (M8 Step 4).
  final List<Map<String, Object?>> spawnConfigBlocks = [];

  @override
  Future<LoadedExtension> spawn({
    required Uri uri,
    required Duration handshakeTimeout,
    Map<String, Object?> configBlocks = const {},
  }) async {
    spawnCalls.add(uri);
    spawnConfigBlocks.add(configBlocks);
    final wait = gate;
    if (wait != null) await wait();
    final presetError = error;
    if (presetError != null) throw presetError;
    return _byUri[uri] ?? loaded!;
  }
}

/// A [HostApiFactory] that counts [build] calls, records each build, and
/// returns a fail-closed [HostApi] over no-op collaborators.
///
/// A rejected load must never reach the factory: a register-then-rollback
/// design would build the API and leave it attached.
final class FakeHostApiFactory implements HostApiFactory {
  /// Number of [build] calls.
  int buildCount = 0;

  /// The extension id of every [build] call, in order.
  final List<String> builtExtensionIds = <String>[];

  /// The approval of every [build] call, in order.
  final List<EffectiveApproval> builtApprovals = <EffectiveApproval>[];

  @override
  HostApi build(String extensionId, EffectiveApproval approval) {
    buildCount++;
    builtExtensionIds.add(extensionId);
    builtApprovals.add(approval);
    return HostApi(
      permissions: approval.permissions,
      extensionId: extensionId,
      secrets: _NoopSecrets(),
      files: _NoopFiles(),
      net: _NoopNet(),
      memory: _NoopMemory(),
      journal: FakeJournal(),
    );
  }
}

final class _NoopSecrets implements SecretStore {
  @override
  Future<String?> read(String name) async => null;
}

final class _NoopFiles implements HostFileSystem {
  @override
  Future<List<int>> read(String path) async => const [];

  @override
  Future<void> write(String path, List<int> bytes) async {}

  @override
  Future<void> create(String path, List<int> bytes) async {}

  @override
  Future<void> delete(String path) async {}

  @override
  Future<List<String>> list(String path) async => const [];

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      const [];
}

final class _NoopNet implements HostNet {
  @override
  Future<String> get(Uri uri) async => '';
}

final class _NoopMemory implements MemoryPort {
  @override
  Future<MemoryId> store(
    MemoryDraft draft, {
    required RunId? runId,
    required bool untrusted,
  }) async => MemoryId('mem');

  @override
  Future<List<MemoryEntry>> recall(MemoryQuery query) async => const [];

  @override
  Future<void> forget(MemoryId id) async {}
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The ambient per-run host scope a host-call resolves against (ADR-0030;
/// docs/spec/task-mode.md, section 29.2).
///
/// A built-in extension's [ExtensionContext.host] is fixed when the generated
/// entry registers the extension, before any run exists, but the real
/// [HostApi] needs the run's workspace root and id. The daemon wraps each run's
/// execution in [run], which publishes the run's [scope] as a zone value; the
/// built-in host client reads [current] on the first host-call inside the run
/// and builds the per-run [HostApi] from it. Outside a run (or a test that
/// never enters [run]) [current] is `null` and the built-in host stays
/// fail-closed. A loaded extension resolves its own host from the scope through
/// [RunHostScope.loadedHost] using its static grant.
library;

import 'dart:async';

import '../domain/ids.dart';
import 'host_api.dart';

/// The effective grant of the built-in `workspace` extension for a task run
/// (ADR-0030; docs/spec/task-mode.md, section 29.1).
///
/// The workspace file operations need `host.fs:<root>`. `host.shell` is granted
/// only when [shellAllowlist] is non-empty: shell is disabled unless the profile
/// configures an allowlist, so a run without one fails the permission check at
/// the host boundary. With a non-empty allowlist the gate still admits only
/// allowlisted argv prefixes.
EffectiveApproval workspaceHostApproval({
  required String root,
  required List<List<String>> shellAllowlist,
}) {
  final permissions = <String>{'host.fs:$root'};
  if (shellAllowlist.isNotEmpty) permissions.add('host.shell');
  return EffectiveApproval(
    EffectivePermissions(permissions),
    const <String>{},
    const <String>{},
  );
}

/// The per-run host context a host-call resolves against.
///
/// [factory] is the per-run [HostApiFactory] (root and run id fixed); [root] is
/// the run's workspace root, or `null` when the run has none (a chat run).
/// [builtInExtensionId] and [builtInApproval] are the grant for the built-in
/// `workspace` extension only: a loaded extension never inherits them, it
/// receives its own static owner-approved grant through [loadedHost].
final class RunHostScope {
  /// Creates the scope for [runId] rooted at [root].
  new({
    required this.runId,
    required this.root,
    required this.factory,
    required this.builtInExtensionId,
    required this.builtInApproval,
  });

  /// The run the host-calls belong to.
  final RunId runId;

  /// The run's workspace root every host path is confined to, or `null` when
  /// the run has no workspace.
  final String? root;

  /// The per-run factory the host client builds the [HostApi] from.
  final HostApiFactory factory;

  /// The built-in extension the built-in grant is for.
  final String builtInExtensionId;

  /// The effective grant the built-in extension's [HostApi] checks on every
  /// call.
  final EffectiveApproval builtInApproval;

  bool _closed = false;

  /// Whether the run body has completed (normally or with an error).
  ///
  /// A closed scope must not serve a host: [loadedHost] returns `null` for a
  /// loaded extension, and the built-in client denies a call whose zone still
  /// carries a closed scope. It does not rebuild for the next run; a new run
  /// gets a new scope.
  bool get isClosed => _closed;

  static const Object _key = #runHostScope;

  /// The scope of the current run, or `null` outside a [run] body.
  static RunHostScope? get current => Zone.current[_key] as RunHostScope?;

  /// Builds a host for a loaded extension over its static owner-approved
  /// [permissions], or `null` when the scope is closed.
  ///
  /// The built-in grant is never used here: a loaded extension's id is its
  /// verified manifest id and its permissions are the static approval.
  HostApi? loadedHost(String extensionId, Set<String> permissions) {
    if (_closed) return null;
    return factory.build(
      extensionId,
      EffectiveApproval(
        EffectivePermissions(permissions),
        const <String>{},
        const <String>{},
      ),
    );
  }

  /// Runs [body] with [scope] published as the current run's host scope, then
  /// closes the scope.
  ///
  /// The zone value propagates to every async continuation scheduled inside
  /// [body], so a tool call the loop awaits sees the run's scope. The scope is
  /// closed in a `finally`, so a resumed run gets a fresh scope rather than
  /// reusing a closed one.
  static Future<T> run<T>({
    required RunHostScope scope,
    required Future<T> Function() body,
  }) async {
    try {
      return await runZoned(body, zoneValues: <Object, Object?>{_key: scope});
    } finally {
      scope._closed = true;
    }
  }
}

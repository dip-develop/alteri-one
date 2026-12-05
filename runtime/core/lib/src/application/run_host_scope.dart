// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The ambient per-run host scope a built-in extension's host-call resolves
/// against (ADR-0030; docs/spec/task-mode.md, section 29.2).
///
/// A built-in extension's [ExtensionContext.host] is fixed when the generated
/// entry registers the extension, before any run exists, but the real
/// [HostApi] needs the run's workspace root and id. The daemon wraps each run's
/// execution in [run], which publishes the run's [scope] as a zone value; the
/// built-in host client reads [current] on the first host-call inside the run
/// and builds the per-run [HostApi] from it. Outside a run (a chat run without
/// a task workspace, or a test that never enters [run]) [current] is `null` and
/// the built-in host stays fail-closed.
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

/// The per-run host context a built-in extension's host-call resolves against.
///
/// [factory] is the per-run [HostApiFactory] (root and run id fixed); [root] is
/// the run's workspace root; [extensionId] and [approval] name the built-in
/// extension the host is built for. Only the built-in `workspace` extension
/// makes host-calls in the MVP, so a single scope per run is enough; resolving
/// a different grant per built-in extension is a documented residual (ADR-0030).
final class RunHostScope {
  /// Creates the scope for [runId] rooted at [root].
  const new({
    required this.runId,
    required this.root,
    required this.factory,
    required this.extensionId,
    required this.approval,
  });

  /// The run the host-calls belong to.
  final RunId runId;

  /// The run's workspace root every host path is confined to.
  final String root;

  /// The per-run factory the host client builds the [HostApi] from.
  final HostApiFactory factory;

  /// The built-in extension the host is built for.
  final String extensionId;

  /// The effective grant the built [HostApi] checks on every call.
  final EffectiveApproval approval;

  static const Object _key = #runHostScope;

  /// The scope of the current run, or `null` outside a [run] body.
  static RunHostScope? get current => Zone.current[_key] as RunHostScope?;

  /// Runs [body] with [scope] published as the current run's host scope.
  ///
  /// The zone value propagates to every async continuation scheduled inside
  /// [body], so a tool call the loop awaits sees the run's scope.
  static T run<T>({required RunHostScope scope, required T Function() body}) =>
      runZoned(body, zoneValues: <Object, Object?>{_key: scope});
}

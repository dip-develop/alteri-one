// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The per-run host scope (ADR-0030; docs/spec/task-mode.md, section 29.2).
library;

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import 'agent_fakes.dart';
import 'extension_fakes.dart';

HostApiFactory _daemonFactory(String? root) => DaemonHostApiFactory(
  root: root,
  secrets: const FailClosedSecretStore(),
  net: const FailClosedHostNet(),
  memory: const FailClosedMemoryPort(),
  journal: FakeJournal(),
);

RunHostScope _scope({String? root = '/repo', HostApiFactory? factory}) =>
    RunHostScope(
      runId: RunId('run-0'),
      root: root,
      factory: factory ?? _daemonFactory(root),
      builtInExtensionId: 'workspace',
      builtInApproval: workspaceHostApproval(
        root: '/repo',
        shellAllowlist: const <List<String>>[],
      ),
    );

void main() {
  test('loadedHost builds over the extension id and the given permissions, '
      'not the built-in grant', () {
    final factory = FakeHostApiFactory();
    final scope = _scope(factory: factory);

    final host = scope.loadedHost('weather', const {'host.memory.read'});

    expect(host, isNotNull);
    expect(factory.builtExtensionIds, ['weather']);
    final approval = factory.builtApprovals.single;
    expect(approval.permissions.granted, {'host.memory.read'});
    expect(approval.observes, isEmpty);
    expect(approval.skills, isEmpty);
    // The built-in grant is present but is never consulted for a loaded
    // extension.
    expect(scope.builtInApproval.permissions.grants('host.fs:/repo'), isTrue);
  });

  test(
    'a scope with no root builds a host whose filesystem rejects every path',
    () async {
      final scope = _scope(root: null, factory: _daemonFactory(null));

      final host = scope.loadedHost('weather', const {'host.fs:/repo'})!;

      await expectLater(
        host.readText('/repo/a.txt'),
        throwsA(isA<InvalidPathException>()),
      );
    },
  );

  test('run closes the scope when the body future completes', () async {
    final normal = _scope();
    final result = await RunHostScope.run(scope: normal, body: () async => 7);
    expect(result, 7);
    expect(normal.isClosed, isTrue);

    final failing = _scope();
    await expectLater(
      RunHostScope.run<void>(
        scope: failing,
        body: () async => throw StateError('boom'),
      ),
      throwsA(isA<StateError>()),
    );
    expect(failing.isClosed, isTrue);
  });

  test('loadedHost returns null once the scope is closed', () async {
    final scope = _scope();
    await RunHostScope.run(scope: scope, body: () async {});

    expect(scope.isClosed, isTrue);
    expect(scope.loadedHost('weather', const {'host.fs:/repo'}), isNull);
  });
}

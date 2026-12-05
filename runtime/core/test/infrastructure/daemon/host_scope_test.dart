// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The per-run grant the daemon builds for the built-in `workspace` extension
/// (ADR-0030; docs/spec/task-mode.md, section 29.1).
library;

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import '../../application/agent_fakes.dart';

/// A [HostShell] that records the argv it receives and succeeds.
final class RecordingShell implements HostShell {
  /// The argv of every run, in order.
  final List<List<String>> calls = [];

  @override
  Future<Map<String, Object?>> run(List<String> argv) async {
    calls.add(List<String>.of(argv));
    return const {'exitCode': 0, 'stdout': '', 'stderr': ''};
  }
}

void main() {
  late RecordingShell shell;

  setUp(() => shell = RecordingShell());

  // Builds the host exactly as the daemon's per-run scope does: the same grant
  // helper and the same factory, so the test exercises the shipped wiring.
  HostApi apiFor(EffectiveApproval grant, List<List<String>> allowlist) =>
      DaemonHostApiFactory(
        root: '/repo',
        secrets: const FailClosedSecretStore(),
        net: const FailClosedHostNet(),
        memory: const FailClosedMemoryPort(),
        journal: FakeJournal(),
        shell: shell,
        shellAllowlist: allowlist,
      ).build('workspace', grant);

  group('workspaceHostApproval', () {
    test('an empty allowlist does not grant host.shell', () async {
      final grant = workspaceHostApproval(
        root: '/repo',
        shellAllowlist: const <List<String>>[],
      );

      expect(grant.permissions.grants('host.fs:/repo'), isTrue);
      expect(grant.permissions.grants('host.shell'), isFalse);

      // The host rejects the call before the allowlist or the effect runs.
      await expectLater(
        apiFor(grant, const []).shellRun(const ['echo', 'hi']),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(shell.calls, isEmpty);
    });

    test(
      'an allowlist grants host.shell and admits only matching argv',
      () async {
        const allowlist = [
          ['dart', 'test'],
        ];
        final grant = workspaceHostApproval(
          root: '/repo',
          shellAllowlist: allowlist,
        );

        expect(grant.permissions.grants('host.shell'), isTrue);
        final api = apiFor(grant, allowlist);

        await api.shellRun(const ['dart', 'test', '-r', 'expanded']);
        expect(shell.calls, [
          ['dart', 'test', '-r', 'expanded'],
        ]);

        await expectLater(
          api.shellRun(const ['rm', '-rf', '/data']),
          throwsA(isA<ShellRejectedException>()),
        );
        expect(shell.calls, hasLength(1), reason: 'the denied argv never runs');
      },
    );
  });
}

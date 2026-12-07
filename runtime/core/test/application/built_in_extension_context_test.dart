// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Built-in host-call parity (docs/spec/extensions.md, section 11.7; ADR-0030):
/// a built-in extension reaches the host through `ctx.host`, backed by a
/// [HostApiClient] over the core [HostApi] with no frame transport, and the
/// default context is fail-closed.
library;

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

final class _NoopSecrets implements SecretStore {
  @override
  Future<String?> read(String name) async => null;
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

final class _NoopJournal implements JournalPort {
  final List<String> denials = <String>[];

  @override
  Future<void> hostCallDenied(
    String extensionId,
    String operation,
    String permission,
  ) async => denials.add('$extensionId $operation $permission');

  @override
  Future<int> runStarted(RunId runId, String profile) async => 0;

  @override
  Future<int> runFinished(RunId runId, String state, String? result) async => 0;

  @override
  Future<int> started(RunId runId, String tool, Risk risk) async => 0;

  @override
  Future<int> modelStarted(RunId runId) async => 0;

  @override
  Future<void> denied(
    RunId runId,
    String tool,
    Risk risk,
    String reason,
  ) async {}

  @override
  Future<void> finished(
    RunId runId,
    int seq,
    InvocationStatus status,
    String? error,
  ) async {}

  @override
  Future<List<Invocation>> forRun(RunId runId) async => const [];

  @override
  Future<List<ModelCall>> modelCallsForRun(RunId runId) async => const [];

  @override
  Future<List<LifecycleRecord>> lifecycleAfter(int seq) async => const [];

  @override
  Future<int> approvalRequested(
    RunId runId,
    ApprovalId id,
    String tool,
    DateTime deadline,
  ) async => 0;

  @override
  Future<int> approvalResolved(
    ApprovalId id, {
    required bool granted,
    required String reason,
    DateTime? at,
  }) async => 0;

  @override
  Future<ApprovalRecord?> approvalById(ApprovalId id) async => null;

  @override
  Future<List<ApprovalRecord>> approvalsForRun(RunId runId) async => const [];

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) async => 0;

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) async => const [];

  @override
  Future<int> appendCompaction({
    required RunId runId,
    required int fromSeq,
    required int toSeq,
    required String summary,
    required Set<UntrustedSource> taints,
  }) async => 0;

  @override
  Future<List<CompactionRecord>> compactionsForRun(RunId runId) async =>
      const [];

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) async {}

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) async => const [];

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) async => null;

  @override
  Future<int> appendHostEffect(
    RunId runId,
    HostEffectOp op,
    String path,
    Risk risk, {
    String? beforeHash,
    String? afterHash,
  }) async => 0;

  @override
  Future<List<HostEffectRecord>> hostEffectsForRun(RunId runId) async =>
      const [];
}

/// A [HostApiFactory] returning one fixed host and counting builds, so a test
/// can prove a closed scope never rebuilds or reuses it.
final class _FixedHostFactory implements HostApiFactory {
  new(this.api);

  final HostApi api;
  int buildCount = 0;

  @override
  HostApi build(String extensionId, EffectiveApproval approval) {
    buildCount++;
    return api;
  }
}

void main() {
  test('the default built-in host is fail-closed', () async {
    final context = BuiltInExtensionContext();

    await expectLater(
      context.host.read('/data/a.txt'),
      throwsA(
        isA<HostCallException>().having(
          (HostCallException e) => e.code,
          'code',
          'forbidden',
        ),
      ),
    );
  });

  test('a granted built-in host reads through the HostApi', () async {
    final files = RecordingHostFileSystem(
      files: {
        '/data/a.txt': [104, 105],
      },
    );
    final api = HostApi(
      permissions: EffectivePermissions(const {'host.fs:/data'}),
      extensionId: 'workspace',
      secrets: _NoopSecrets(),
      files: files,
      net: _NoopNet(),
      memory: _NoopMemory(),
      journal: _NoopJournal(),
    );
    final context = BuiltInExtensionContext(host: HostApiClient(api));

    // The same source runs built-in and loaded: a tool that calls ctx.host.
    context.tool(
      ToolSpec.defaults(
        name: 'reader',
        llmName: 'workspace__reader',
        description: 'reads a file',
        risk: Risk.read,
      ),
      (input) => context.host.read(input['path'] as String),
    );

    final output = await context.registry
        .snapshot('default')
        .tools
        .firstWhere((t) => t.spec.name == 'reader')
        .call({'path': '/data/a.txt'}, CancelToken());

    expect(output, 'hi');
    expect(files.reads, ['/data/a.txt']);
  });

  test('a denied built-in host call surfaces HostCallException', () async {
    final api = HostApi(
      permissions: EffectivePermissions(const {'host.fs:/data'}),
      extensionId: 'workspace',
      secrets: _NoopSecrets(),
      files: RecordingHostFileSystem(),
      net: _NoopNet(),
      memory: _NoopMemory(),
      journal: _NoopJournal(),
    );
    final context = BuiltInExtensionContext(host: HostApiClient(api));

    await expectLater(
      context.host.read('/etc/passwd'),
      throwsA(
        isA<HostCallException>().having(
          (HostCallException e) => e.code,
          'code',
          'forbidden',
        ),
      ),
    );
  });

  test('the built-in context serves the mcp config block (M8 Step 4)', () async {
    // The host derives the block from the core-owned specs (no core->extension
    // import) and hands the plain JSON map to the context.
    final block = mcpBlockFromSpecs([
      McpServerSpec(
        id: 'issues',
        transport: 'stdio',
        command: ['example-mcp-server'],
        args: ['--stdio'],
        permissions: ['process:example-mcp-server'],
        envAllow: ['ISSUES_TOKEN'],
        maxOutputBytes: 4096,
        defaultRisk: Risk.external,
        overrides: {'create_issue': Risk.destructive},
      ),
    ]);
    final context = BuiltInExtensionContext(blocks: {'mcp': block});

    final delivered = context.config('mcp') as Map<String, Object?>;
    expect(delivered['servers'], {
      'issues': {
        'transport': 'stdio',
        'command': ['example-mcp-server'],
        'args': ['--stdio'],
        'permissions': ['process:example-mcp-server'],
        'env_allow': ['ISSUES_TOKEN'],
        'max_output_bytes': 4096,
        'tools': {
          'default_risk': 'external',
          'overrides': {'create_issue': 'destructive'},
        },
      },
    });
    // A block the host never delivered is null.
    expect(context.config('other'), isNull);
  });

  test('a built-in host call whose scope has closed is denied', () async {
    final files = RecordingHostFileSystem(
      files: {
        '/data/a.txt': [104, 105],
      },
    );
    final api = HostApi(
      permissions: EffectivePermissions(const {'host.fs:/data'}),
      extensionId: 'workspace',
      secrets: _NoopSecrets(),
      files: files,
      net: _NoopNet(),
      memory: _NoopMemory(),
      journal: _NoopJournal(),
    );
    final factory = _FixedHostFactory(api);
    final scope = RunHostScope(
      runId: RunId('run-0'),
      root: '/data',
      factory: factory,
      builtInExtensionId: 'workspace',
      builtInApproval: EffectiveApproval(
        EffectivePermissions(const {'host.fs:/data'}),
        const <String>{},
        const <String>{},
      ),
    );
    final context = BuiltInExtensionContext();
    Future<String>? leaked;

    await RunHostScope.run(
      scope: scope,
      body: () async {
        // Prime the per-run cache.
        expect(await context.host.read('/data/a.txt'), 'hi');
        // A continuation scheduled in this zone outlives the run body, the way
        // a timed-out tool call can.
        leaked = Future<String>.delayed(
          const Duration(milliseconds: 20),
          () => context.host.read('/data/a.txt'),
        );
      },
    );
    expect(scope.isClosed, isTrue);

    await expectLater(
      leaked!,
      throwsA(
        isA<HostCallException>().having(
          (HostCallException e) => e.code,
          'code',
          'forbidden',
        ),
      ),
    );
    expect(factory.buildCount, 1);
    expect(files.reads, ['/data/a.txt']);
  });
}

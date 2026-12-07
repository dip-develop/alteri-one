// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// A [SecretStore] over a fixed map, counting reads.
final class _FakeSecretStore implements SecretStore {
  new(this._values);

  final Map<String, String> _values;
  int reads = 0;

  @override
  Future<String?> read(String name) async {
    reads++;
    return _values[name];
  }
}

/// A [HostFileSystem] over fixed maps, counting calls.
final class _FakeFileSystem implements HostFileSystem {
  new({Map<String, List<int>>? files})
    : _files = <String, List<int>>{...?files};

  final Map<String, List<int>> _files;
  int reads = 0;
  int writes = 0;

  @override
  Future<List<int>> read(String path) async {
    reads++;
    return _files[path] ?? const [];
  }

  @override
  Future<void> write(String path, List<int> bytes) async {
    writes++;
    _files[path] = bytes;
  }

  @override
  Future<void> create(String path, List<int> bytes) async {
    writes++;
    _files[path] = bytes;
  }

  @override
  Future<void> delete(String path) async {
    _files.remove(path);
  }

  @override
  Future<List<String>> list(String path) async => _files.keys.toList();

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      const [];
}

/// A [HostNet] returning a fixed body, counting calls.
final class _FakeNet implements HostNet {
  new(this._body);

  final String _body;
  int calls = 0;
  final List<Uri> uris = [];

  @override
  Future<String> get(Uri uri) async {
    calls++;
    uris.add(uri);
    return _body;
  }
}

/// A [HostProcess] over fixed handles, counting calls.
final class _FakeProcess implements HostProcess {
  final Map<String, List<int>> stdout = <String, List<int>>{};
  final Map<String, List<int>> stderr = <String, List<int>>{};
  final List<List<String>> starts = <List<String>>[];
  final List<Map<String, String>> envs = <Map<String, String>>[];
  final List<String> killed = <String>[];
  int closeCalls = 0;
  int _next = 0;

  @override
  Future<HostProcessHandle> start(
    List<String> argv, {
    Map<String, String> env = const {},
    String? cwd,
  }) async {
    starts.add(List.of(argv));
    envs.add(Map.of(env));
    final id = 'proc-$_next';
    _next++;
    stdout[id] = const [];
    stderr[id] = const [];
    return HostProcessHandle(id);
  }

  @override
  Future<void> writeStdin(HostProcessHandle handle, List<int> data) async {}

  @override
  Future<HostProcessRead> readStdout(
    HostProcessHandle handle, {
    int maxBytes = 65536,
  }) async => HostProcessRead(stdout[handle.id] ?? const [], false);

  @override
  Future<HostProcessRead> readStderr(
    HostProcessHandle handle, {
    int maxBytes = 65536,
  }) async => HostProcessRead(stderr[handle.id] ?? const [], true);

  @override
  Future<void> kill(HostProcessHandle handle) async {
    killed.add(handle.id);
  }

  @override
  void close() => closeCalls++;
}

/// A [HostHttpClient] returning a fixed response, counting calls.
final class _FakeHttpClient implements HostHttpClient {
  new();

  final List<String> requests = <String>[];
  final List<String> closed = <String>[];
  int closeAllCalls = 0;
  int _next = 0;

  @override
  Future<({HostHttpHandle handle, HostHttpResponse response})> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
  }) async {
    requests.add('$method ${uri.toString()}');
    final id = 'net-$_next';
    _next++;
    return (
      handle: HostHttpHandle(id),
      response: const HostHttpResponse(200, {'content-length': '2'}),
    );
  }

  @override
  Future<HostHttpRead> readBody(
    HostHttpHandle handle, {
    int maxBytes = 65536,
  }) async => const HostHttpRead([104, 105], true);

  @override
  Future<void> close(HostHttpHandle handle) async {
    closed.add(handle.id);
  }

  @override
  void closeAll() => closeAllCalls++;
}

/// A [MemoryPort] returning fixed values, counting calls.
final class _FakeMemory implements MemoryPort {
  new({List<MemoryEntry>? recall}) : _recall = recall ?? const [];

  final List<MemoryEntry> _recall;
  int stores = 0;
  int recalls = 0;

  @override
  Future<MemoryId> store(
    MemoryDraft draft, {
    required RunId? runId,
    required bool untrusted,
  }) async {
    stores++;
    return MemoryId('mem-1');
  }

  @override
  Future<List<MemoryEntry>> recall(MemoryQuery query) async {
    recalls++;
    return _recall;
  }

  @override
  Future<void> forget(MemoryId id) async {}
}

/// A [HostArtifactStore] that counts puts and runs [onPut] at put time, so a
/// test can observe what had already been journalled when the bytes were stored.
final class _RecordingArtifactStore implements HostArtifactStore {
  new({this.onPut});

  /// Invoked when [put] runs, before the reference is returned.
  final void Function()? onPut;

  /// The number of [put] calls.
  int puts = 0;

  @override
  Future<Map<String, Object?>> put(List<int> content) async {
    puts++;
    onPut?.call();
    return {'sha256': 'sha', 'size': content.length};
  }
}

/// A [JournalPort] that records denied host-calls and no-ops the rest.
final class _FakeJournal implements JournalPort {
  final List<String> hostCallDenials = [];
  final List<({HostEffectOp op, String path, Risk risk})> hostEffects = [];

  @override
  Future<void> hostCallDenied(
    String extensionId,
    String operation,
    String permission,
  ) async {
    hostCallDenials.add('$extensionId $operation $permission');
  }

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
  }) async {
    hostEffects.add((op: op, path: path, risk: risk));
    return 0;
  }

  @override
  Future<List<HostEffectRecord>> hostEffectsForRun(RunId runId) async =>
      const [];
}

/// A [JournalPort] whose host-effect write fails, to prove fail-closed.
final class _FailingEffectJournal extends _FakeJournal {
  @override
  Future<int> appendHostEffect(
    RunId runId,
    HostEffectOp op,
    String path,
    Risk risk, {
    String? beforeHash,
    String? afterHash,
  }) async => throw StateError('journal down');
}

/// Builds a [HostApi] over fresh fakes, returned so a test can inspect them.
({
  HostApi api,
  _FakeSecretStore secrets,
  _FakeFileSystem files,
  _FakeNet net,
  _FakeProcess process,
  _FakeHttpClient http,
  _FakeMemory memory,
  _FakeJournal journal,
})
_build({
  Set<String> permissions = const {},
  String extensionId = 'weather',
  Map<String, String>? secretValues,
  Map<String, List<int>>? files,
  String netBody = 'ok',
}) {
  final secrets = _FakeSecretStore(secretValues ?? const {});
  final file = _FakeFileSystem(files: files);
  final net = _FakeNet(netBody);
  final process = _FakeProcess();
  final http = _FakeHttpClient();
  final memory = _FakeMemory();
  final journal = _FakeJournal();
  final api = HostApi(
    permissions: EffectivePermissions(permissions),
    extensionId: extensionId,
    secrets: secrets,
    files: file,
    net: net,
    process: process,
    http: http,
    memory: memory,
    journal: journal,
  );
  return (
    api: api,
    secrets: secrets,
    files: file,
    net: net,
    process: process,
    http: http,
    memory: memory,
    journal: journal,
  );
}

/// Builds a `host.shell`-granted [HostApi] over [shell], so a test can prove
/// whether an argv reached the effect.
HostApi _shellApi({
  required _FakeJournal journal,
  required RecordingHostShell shell,
  List<List<String>> shellAllowlist = const [],
  HostEffectJournal? hostEffects,
}) => HostApi(
  permissions: EffectivePermissions(const {'host.shell'}),
  extensionId: 'workspace',
  secrets: _FakeSecretStore(const {}),
  files: _FakeFileSystem(),
  net: _FakeNet(''),
  memory: _FakeMemory(),
  journal: journal,
  shell: shell,
  shellAllowlist: shellAllowlist,
  hostEffects: hostEffects,
);

void main() {
  test(
    'secret is allowed with host.secret:<name> and reaches the store',
    () async {
      final h = _build(
        permissions: {'host.secret:API_KEY'},
        secretValues: {'API_KEY': 's3cr3t'},
      );

      final value = await h.api.secret('API_KEY');

      expect(value, 's3cr3t');
      expect(h.secrets.reads, 1);
      expect(h.journal.hostCallDenials, isEmpty);
    },
  );

  test('secret is denied without the permission and is journalled', () async {
    final h = _build(
      permissions: const {'host.secret:OTHER'},
      secretValues: {'API_KEY': 's3cr3t'},
    );

    await expectLater(
      h.api.secret('API_KEY'),
      throwsA(isA<HostCallForbidden>()),
    );
    expect(h.secrets.reads, 0, reason: 'the effect must not be reached');
    expect(h.journal.hostCallDenials, ['weather secret host.secret:API_KEY']);
  });

  test(
    'secret value is returned only to the caller, never a tool value',
    () async {
      final h = _build(
        permissions: {'host.secret:API_KEY'},
        secretValues: {'API_KEY': 's3cr3t'},
      );

      final value = await h.api.secret('API_KEY');

      // The secret op returns the raw value to the extension; it is not wrapped
      // in any model-visible structure.
      expect(value, isA<String>());
      expect(value, 's3cr3t');
    },
  );

  test('readFile is allowed with host.fs:<path>', () async {
    final h = _build(
      permissions: {'host.fs:/data/a.txt'},
      files: {
        '/data/a.txt': [1, 2, 3],
      },
    );

    final bytes = await h.api.readFile('/data/a.txt');

    expect(bytes, [1, 2, 3]);
    expect(h.files.reads, 1);
    expect(h.journal.hostCallDenials, isEmpty);
  });

  test('readFile is denied for another path and is journalled', () async {
    final h = _build(permissions: const {'host.fs:/data/a.txt'});

    await expectLater(
      h.api.readFile('/etc/passwd'),
      throwsA(isA<HostCallForbidden>()),
    );
    expect(h.files.reads, 0);
    expect(h.journal.hostCallDenials, ['weather readFile host.fs:/etc/passwd']);
  });

  test('writeFile is allowed with host.fs:<path>', () async {
    final h = _build(permissions: {'host.fs:/data/out.txt'});

    await h.api.writeFile('/data/out.txt', [9, 8]);

    expect(h.files.writes, 1);
    expect(h.journal.hostCallDenials, isEmpty);
  });

  test(
    'writeFile is denied without the permission and is journalled',
    () async {
      final h = _build();

      await expectLater(
        h.api.writeFile('/data/out.txt', [9, 8]),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(h.files.writes, 0);
      expect(h.journal.hostCallDenials, [
        'weather writeFile host.fs:/data/out.txt',
      ]);
    },
  );

  test('memoryStore is allowed with host.memory.write', () async {
    final h = _build(permissions: {'host.memory.write'});

    final id = await h.api.memoryStore(
      MemoryDraft.plain('a fact'),
      runId: null,
      untrusted: false,
    );

    expect(id, MemoryId('mem-1'));
    expect(h.memory.stores, 1);
    expect(h.journal.hostCallDenials, isEmpty);
  });

  test(
    'memoryStore is denied without host.memory.write and is journalled',
    () async {
      final h = _build(permissions: const {'host.memory.read'});

      await expectLater(
        h.api.memoryStore(
          MemoryDraft.plain('a fact'),
          runId: null,
          untrusted: false,
        ),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(h.memory.stores, 0);
      expect(h.journal.hostCallDenials, [
        'weather memoryStore host.memory.write',
      ]);
    },
  );

  test('memoryRecall is allowed with host.memory.read', () async {
    final h = _build(permissions: {'host.memory.read'});

    final entries = await h.api.memoryRecall(MemoryQuery.text('fact'));

    expect(entries, isEmpty);
    expect(h.memory.recalls, 1);
    expect(h.journal.hostCallDenials, isEmpty);
  });

  test(
    'memoryRecall is denied without host.memory.read and is journalled',
    () async {
      final h = _build(permissions: const {'host.memory.write'});

      await expectLater(
        h.api.memoryRecall(MemoryQuery.text('fact')),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(h.memory.recalls, 0);
      expect(h.journal.hostCallDenials, [
        'weather memoryRecall host.memory.read',
      ]);
    },
  );

  test('netGet is allowed for the exact host', () async {
    final h = _build(
      permissions: {'net:api.open-meteo.com'},
      netBody: 'forecast',
    );

    final body = await h.api.netGet(Uri.parse('https://api.open-meteo.com/v1'));

    expect(body, 'forecast');
    expect(h.net.calls, 1);
    expect(h.journal.hostCallDenials, isEmpty);
  });

  test('netGet is denied for a subdomain of an allowed host', () async {
    final h = _build(permissions: const {'net:api.open-meteo.com'});

    await expectLater(
      h.api.netGet(Uri.parse('https://evil.api.open-meteo.com/v1')),
      throwsA(isA<HostCallForbidden>()),
    );
    expect(h.net.calls, 0);
    expect(h.journal.hostCallDenials, [
      'weather netGet net:evil.api.open-meteo.com',
    ]);
  });

  test('netGet is denied for a different host', () async {
    final h = _build(permissions: const {'net:api.open-meteo.com'});

    await expectLater(
      h.api.netGet(Uri.parse('https://example.com/v1')),
      throwsA(isA<HostCallForbidden>()),
    );
    expect(h.net.calls, 0);
    expect(h.journal.hostCallDenials, ['weather netGet net:example.com']);
  });

  test('EffectivePermissions.grants is exact-match only', () {
    final permissions = EffectivePermissions(const {'net:api.example.com'});
    expect(permissions.grants('net:api.example.com'), isTrue);
    expect(permissions.grants('net:sub.api.example.com'), isFalse);
    expect(permissions.grants('net:other.example.com'), isFalse);
  });

  group('HostApi file-system ops', () {
    test('readText is allowed with a covering host.fs root', () async {
      final h = _build(
        permissions: {'host.fs:/data'},
        files: {
          '/data/a.txt': [104, 105],
        },
      );

      expect(await h.api.readText('/data/a.txt'), 'hi');
      expect(h.files.reads, 1);
      expect(h.journal.hostCallDenials, isEmpty);
    });

    test('readText is denied for a sibling path and is journalled', () async {
      final h = _build(permissions: {'host.fs:/data'});

      await expectLater(
        h.api.readText('/data2/a.txt'),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(h.files.reads, 0);
      expect(h.journal.hostCallDenials, [
        'weather readText host.fs:/data2/a.txt',
      ]);
    });

    test('writeText and createText are journalled and allowed', () async {
      final h = _build(permissions: {'host.fs:/data'});

      await h.api.writeText('/data/out.txt', 'hello');
      await h.api.createText('/data/new.txt', 'x');

      expect(h.files.writes, 2);
      expect(h.journal.hostCallDenials, isEmpty);
    });

    test(
      'delete is denied without a covering root and is journalled',
      () async {
        final h = _build(permissions: {'host.fs:/data'});

        await expectLater(
          h.api.delete('/etc/passwd'),
          throwsA(isA<HostCallForbidden>()),
        );
        expect(h.journal.hostCallDenials, [
          'weather delete host.fs:/etc/passwd',
        ]);
      },
    );

    test('list and search are allowed with a covering root', () async {
      final h = _build(permissions: {'host.fs:/data'});

      expect(await h.api.list('/data'), isA<List<String>>());
      expect(await h.api.search('/data', 'needle'), isEmpty);
      expect(h.journal.hostCallDenials, isEmpty);
    });

    test('host.fs subtree grant covers children but not siblings', () {
      final permissions = EffectivePermissions(const {'host.fs:/data'});
      expect(permissions.grantsFs('/data'), isTrue);
      expect(permissions.grantsFs('/data/a/b.txt'), isTrue);
      expect(permissions.grantsFs('/data2'), isFalse);
      expect(permissions.grantsFs('/etc/passwd'), isFalse);
    });
  });

  group('HostApi shell', () {
    test('shell is denied by default and is journalled', () async {
      final h = _build();

      await expectLater(
        h.api.shellRun(const ['echo', 'hi']),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(h.journal.hostCallDenials, ['weather shell host.shell']);
    });

    test('shell runs argv through the HostShell seam when granted', () async {
      final shell = RecordingHostShell(
        result: const {'exitCode': 0, 'stdout': 'hi\n'},
      );
      final api = HostApi(
        permissions: EffectivePermissions(const {'host.shell'}),
        extensionId: 'workspace',
        secrets: _FakeSecretStore(const {}),
        files: _FakeFileSystem(),
        net: _FakeNet(''),
        memory: _FakeMemory(),
        journal: _FakeJournal(),
        shell: shell,
        shellAllowlist: const [
          ['echo'],
        ],
      );

      final result = await api.shellRun(const ['echo', 'hi']);

      expect(result['stdout'], 'hi\n');
      expect(shell.calls, [
        ['echo', 'hi'],
      ]);
    });

    test('shell rejects a metacharacter before running', () async {
      final shell = RecordingHostShell();
      final api = HostApi(
        permissions: EffectivePermissions(const {'host.shell'}),
        extensionId: 'workspace',
        secrets: _FakeSecretStore(const {}),
        files: _FakeFileSystem(),
        net: _FakeNet(''),
        memory: _FakeMemory(),
        journal: _FakeJournal(),
        shell: shell,
        shellAllowlist: const [
          ['echo'],
        ],
      );

      await expectLater(
        api.shellRun(const ['echo', 'a;b']),
        throwsA(isA<ShellRejectedException>()),
      );
      expect(shell.calls, isEmpty, reason: 'the effect must not run');
    });

    test('a shell allowlist admits an exact prefix with extra args', () async {
      final shell = RecordingHostShell();
      final journal = _FakeJournal();
      final api = _shellApi(
        journal: journal,
        shell: shell,
        shellAllowlist: const [
          ['dart', 'test'],
        ],
        hostEffects: HostEffectJournal(journal, RunId('run-1')),
      );

      final result = await api.shellRun(const [
        'dart',
        'test',
        '-r',
        'expanded',
      ]);

      expect(result['exitCode'], 0);
      expect(shell.calls, [
        ['dart', 'test', '-r', 'expanded'],
      ]);
      expect(journal.hostEffects.single.op, HostEffectOp.shell);
      expect(journal.hostEffects.single.risk, Risk.destructive);
    });

    test(
      'a shell allowlist rejects a command not in it with no journal or start',
      () async {
        final shell = RecordingHostShell();
        final journal = _FakeJournal();
        final api = _shellApi(
          journal: journal,
          shell: shell,
          shellAllowlist: const [
            ['dart', 'test'],
          ],
          hostEffects: HostEffectJournal(journal, RunId('run-1')),
        );

        await expectLater(
          api.shellRun(const ['rm', '-rf', '/data']),
          throwsA(isA<ShellRejectedException>()),
        );
        expect(shell.calls, isEmpty, reason: 'the effect must not run');
        expect(journal.hostEffects, isEmpty, reason: 'no effect is journalled');
        expect(journal.hostCallDenials, isEmpty);
      },
    );

    test('a shell allowlist rejects a prefix-boundary mismatch', () async {
      final shell = RecordingHostShell();
      final api = _shellApi(
        journal: _FakeJournal(),
        shell: shell,
        shellAllowlist: const [
          ['dart', 'test'],
        ],
      );

      await expectLater(
        api.shellRun(const ['dart', 'testx']),
        throwsA(isA<ShellRejectedException>()),
      );
      expect(shell.calls, isEmpty);
    });

    test('a shell allowlist rejects a prefix longer than the argv', () async {
      final shell = RecordingHostShell();
      final api = _shellApi(
        journal: _FakeJournal(),
        shell: shell,
        shellAllowlist: const [
          ['dart', 'test', '-r'],
        ],
      );

      await expectLater(
        api.shellRun(const ['dart', 'test']),
        throwsA(isA<ShellRejectedException>()),
      );
      expect(shell.calls, isEmpty);
    });

    test('a shell allowlist matches case-sensitively', () async {
      final shell = RecordingHostShell();
      final api = _shellApi(
        journal: _FakeJournal(),
        shell: shell,
        shellAllowlist: const [
          ['Dart', 'test'],
        ],
      );

      await expectLater(
        api.shellRun(const ['dart', 'test']),
        throwsA(isA<ShellRejectedException>()),
      );
      expect(shell.calls, isEmpty);
    });

    test('an empty shell allowlist rejects every command before any effect', () async {
      final shell = RecordingHostShell();
      final journal = _FakeJournal();
      final api = _shellApi(
        journal: journal,
        shell: shell,
        hostEffects: HostEffectJournal(journal, RunId('run-1')),
      );

      // Fail-closed even though the direct caller granted `host.shell`: the
      // daemon grants it only for a non-empty allowlist, but the host API does
      // not rely on that (defense in depth).
      await expectLater(
        api.shellRun(const ['anything', 'goes']),
        throwsA(isA<ShellRejectedException>()),
      );
      expect(shell.calls, isEmpty, reason: 'the effect must not run');
      expect(journal.hostEffects, isEmpty, reason: 'no effect is journalled');
      expect(journal.hostCallDenials, isEmpty);
    });

    test(
      'DaemonHostApiFactory wires shellAllowlist into the built HostApi',
      () async {
        final shell = RecordingHostShell();
        final factory = DaemonHostApiFactory(
          root: Directory.systemTemp.path,
          secrets: _FakeSecretStore(const {}),
          net: _FakeNet(''),
          memory: _FakeMemory(),
          journal: _FakeJournal(),
          shell: shell,
          shellAllowlist: const [
            ['dart', 'test'],
          ],
        );
        final api = factory.build(
          'workspace',
          EffectiveApproval(
            EffectivePermissions(const {'host.shell'}),
            const <String>{},
            const <String>{},
          ),
        );

        await api.shellRun(const ['dart', 'test', '-r', 'expanded']);
        await expectLater(
          api.shellRun(const ['rm', '-rf', 'x']),
          throwsA(isA<ShellRejectedException>()),
        );
        expect(shell.calls, [
          ['dart', 'test', '-r', 'expanded'],
        ]);
      },
    );

    test('dispatch maps an unknown op to InvalidRequestException', () async {
      final h = _build();

      await expectLater(
        h.api.dispatch('bogus', const {}),
        throwsA(isA<InvalidRequestException>()),
      );
    });
  });

  group('HostApi process', () {
    test(
      'processStart is denied without process:<id> and is journalled',
      () async {
        final h = _build();

        await expectLater(
          h.api.processStart(const ['x'], id: 'lsp'),
          throwsA(isA<HostCallForbidden>()),
        );
        expect(h.process.starts, isEmpty);
        expect(h.journal.hostCallDenials, [
          'weather process.start process:lsp',
        ]);
      },
    );

    test('processStart runs with env from env_allow only', () async {
      final h = _build(
        permissions: {'process:lsp', 'host.secret:TOKEN'},
        secretValues: {'TOKEN': 's3cr3t'},
      );

      final handle = await h.api.processStart(
        const ['dart', 'language-server'],
        id: 'lsp',
        envAllow: const ['TOKEN'],
      );

      expect(h.process.starts, [
        ['dart', 'language-server'],
      ]);
      // Only the allowlisted variable is passed.
      expect(h.process.envs.single, {'TOKEN': 's3cr3t'});
      expect(handle.id, startsWith('proc-'));
      expect(h.journal.hostCallDenials, isEmpty);
    });

    test('processStart fails when an env_allow secret is missing', () async {
      final h = _build(permissions: {'process:lsp', 'host.secret:MISSING'});

      await expectLater(
        h.api.processStart(const ['x'], id: 'lsp', envAllow: const ['MISSING']),
        throwsA(isA<StateError>()),
      );
      expect(h.process.starts, isEmpty, reason: 'the effect must not run');
    });

    test(
      'process.kill is allowed with process:<id> and does not journal',
      () async {
        final h = _build(permissions: {'process:proc-9'});

        await h.api.processKill(const HostProcessHandle('proc-9'));

        expect(h.process.killed, ['proc-9']);
        // No host-effect record is written for a kill.
        expect(h.journal.hostCallDenials, isEmpty);
      },
    );

    test('process reads/writes require the exact process permission', () async {
      final h = _build(permissions: const {'process:other'});

      await expectLater(
        h.api.processReadStdout(const HostProcessHandle('proc-1')),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(h.journal.hostCallDenials, [
        'weather process.read_stdout process:proc-1',
      ]);
    });

    test('dispatch process.start returns a handle id map', () async {
      final h = _build(permissions: {'process:lsp'});

      final result = await h.api.dispatch('process.start', {
        'argv': ['x'],
        'id': 'lsp',
      });

      expect(result, isA<Map<String, Object?>>());
      expect((result! as Map)['id'], startsWith('proc-'));
    });

    test('close() closes the process and http seams', () async {
      final h = _build();

      h.api.close();

      expect(h.process.closeCalls, 1);
      expect(h.http.closeAllCalls, 1);
    });

    test(
      'processStart journals a destructive processSpawn before start',
      () async {
        final journal = _FakeJournal();
        final process = _FakeProcess();
        final api = HostApi(
          permissions: EffectivePermissions(const {'process:lsp'}),
          extensionId: 'mcp',
          secrets: _FakeSecretStore(const {}),
          files: _FakeFileSystem(),
          net: _FakeNet(''),
          process: process,
          http: _FakeHttpClient(),
          memory: _FakeMemory(),
          journal: journal,
          hostEffects: HostEffectJournal(journal, RunId('run-1')),
        );

        await api.processStart(const ['server', '--stdio'], id: 'lsp');

        expect(journal.hostEffects.single.op, HostEffectOp.processSpawn);
        expect(journal.hostEffects.single.path, 'server --stdio');
        expect(journal.hostEffects.single.risk, Risk.destructive);
        expect(process.starts, hasLength(1));
      },
    );

    test('a journaling failure aborts the spawn (fail-closed)', () async {
      final journal = _FailingEffectJournal();
      final process = _FakeProcess();
      final api = HostApi(
        permissions: EffectivePermissions(const {'process:lsp'}),
        extensionId: 'mcp',
        secrets: _FakeSecretStore(const {}),
        files: _FakeFileSystem(),
        net: _FakeNet(''),
        process: process,
        http: _FakeHttpClient(),
        memory: _FakeMemory(),
        journal: journal,
        hostEffects: HostEffectJournal(journal, RunId('run-1')),
      );

      await expectLater(
        api.processStart(const ['server'], id: 'lsp'),
        throwsA(isA<StateError>()),
      );
      expect(process.starts, isEmpty, reason: 'the effect must not run');
    });
  });

  group('HostApi net', () {
    test('netRequest is denied without the exact net:<host>', () async {
      final h = _build(permissions: const {'net:api.example.net'});

      await expectLater(
        h.api.netRequest('GET', 'https://evil.example.net/x'),
        throwsA(isA<HostCallForbidden>()),
      );
      expect(h.http.requests, isEmpty);
      expect(h.journal.hostCallDenials, [
        'weather net.request net:evil.example.net',
      ]);
    });

    test(
      'netRequest runs for the granted host and records the handle host',
      () async {
        final h = _build(permissions: {'net:api.example.net'});

        final opened = await h.api.netRequest(
          'POST',
          'https://api.example.net/v1',
        );

        expect(h.http.requests, ['POST https://api.example.net/v1']);
        expect(opened.handle.id, startsWith('net-'));
        expect(opened.response.status, 200);

        // A later read_body re-checks the same host permission.
        final read = await h.api.netReadBody(opened.handle);
        expect(read.data, [104, 105]);
        expect(read.eof, isTrue);
      },
    );

    test(
      'netRequest rejects non-https non-loopback before the effect',
      () async {
        final h = _build(permissions: {'net:api.example.net'});

        await expectLater(
          h.api.netRequest('GET', 'http://api.example.net/x'),
          throwsA(isA<InvalidRequestException>()),
        );
        expect(h.http.requests, isEmpty);
      },
    );

    test('netRequest allows plain http to a loopback host', () async {
      final h = _build(permissions: {'net:127.0.0.1'});

      final opened = await h.api.netRequest('GET', 'http://127.0.0.1:8080/x');

      expect(opened.response.status, 200);
      expect(h.http.requests, ['GET http://127.0.0.1:8080/x']);
    });

    test(
      'netClose requires the host permission and closes the handle',
      () async {
        final h = _build(permissions: {'net:api.example.net'});
        final opened = await h.api.netRequest(
          'GET',
          'https://api.example.net/x',
        );

        await h.api.netClose(opened.handle);

        expect(h.http.closed, [opened.handle.id]);
      },
    );

    test('dispatch net.request returns id/status/headers', () async {
      final h = _build(permissions: {'net:api.example.net'});

      final result = await h.api.dispatch('net.request', {
        'method': 'GET',
        'url': 'https://api.example.net/x',
      });

      final map = result! as Map<String, Object?>;
      expect(map['id'], startsWith('net-'));
      expect(map['status'], 200);
      expect(map['headers'], {'content-length': '2'});
    });
  });

  group('HostApi artifact', () {
    test(
      'artifactStore journals an artifactStore write before storing',
      () async {
        var effectsAtPut = -1;
        final journal = _FakeJournal();
        final artifacts = _RecordingArtifactStore(
          onPut: () => effectsAtPut = journal.hostEffects.length,
        );
        final api = HostApi(
          permissions: EffectivePermissions(const {'host.artifact.write'}),
          extensionId: 'mcp',
          secrets: _FakeSecretStore(const {}),
          files: _FakeFileSystem(),
          net: _FakeNet(''),
          memory: _FakeMemory(),
          journal: journal,
          artifacts: artifacts,
          hostEffects: HostEffectJournal(journal, RunId('run-1')),
        );

        final ref = await api.artifactStore([1, 2, 3]);

        expect(
          effectsAtPut,
          1,
          reason: 'the journal record must precede the put',
        );
        expect(journal.hostEffects.single.op, HostEffectOp.artifactStore);
        expect(journal.hostEffects.single.risk, Risk.write);
        expect(artifacts.puts, 1);
        expect(ref, {'sha256': 'sha', 'size': 3});
      },
    );

    test(
      'a journaling failure aborts the artifact put (fail-closed)',
      () async {
        final journal = _FailingEffectJournal();
        final artifacts = _RecordingArtifactStore();
        final api = HostApi(
          permissions: EffectivePermissions(const {'host.artifact.write'}),
          extensionId: 'mcp',
          secrets: _FakeSecretStore(const {}),
          files: _FakeFileSystem(),
          net: _FakeNet(''),
          memory: _FakeMemory(),
          journal: journal,
          artifacts: artifacts,
          hostEffects: HostEffectJournal(journal, RunId('run-1')),
        );

        await expectLater(api.artifactStore([1]), throwsA(isA<StateError>()));
        expect(artifacts.puts, 0, reason: 'the effect must not run');
      },
    );
  });

  group('isLoopbackHost', () {
    test('recognizes loopback hosts', () {
      expect(isLoopbackHost('localhost'), isTrue);
      expect(isLoopbackHost('app.localhost'), isTrue);
      expect(isLoopbackHost('::1'), isTrue);
      expect(isLoopbackHost('127.0.0.1'), isTrue);
      expect(isLoopbackHost('127.255.0.9'), isTrue);
    });

    test('rejects non-loopback hosts', () {
      expect(isLoopbackHost('example.com'), isFalse);
      expect(isLoopbackHost('128.0.0.1'), isFalse);
      expect(isLoopbackHost('127.0.0'), isFalse);
    });
  });

  group('resolveHostWorkspacePath', () {
    test('rejects a parent-directory escape', () async {
      final dir = await Directory.systemTemp.createTemp('host_fs_');
      addTearDown(() => dir.delete(recursive: true));

      expect(
        () => resolveHostWorkspacePath(root: dir.path, path: '../etc/passwd'),
        throwsA(isA<InvalidPathException>()),
      );
    });

    test('rejects a symlink escape', () async {
      final root = await Directory.systemTemp.createTemp('host_fs_root_');
      final outside = await Directory.systemTemp.createTemp('host_fs_out_');
      addTearDown(() async {
        await root.delete(recursive: true);
        await outside.delete(recursive: true);
      });
      await Link('${root.path}/escape').create(outside.path);

      expect(
        () => resolveHostWorkspacePath(
          root: root.path,
          path: 'escape/secret.txt',
        ),
        throwsA(isA<InvalidPathException>()),
      );
    });

    test('allows a path within the root', () async {
      final dir = await Directory.systemTemp.createTemp('host_fs_');
      addTearDown(() => dir.delete(recursive: true));

      final resolved = resolveHostWorkspacePath(
        root: dir.path,
        path: 'sub/a.txt',
      );
      expect(resolved, startsWith(dir.path));
    });
  });
}

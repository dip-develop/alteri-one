// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `dart:io`-backed host file-system, shell, and host-API factory
/// (docs/spec/extensions.md, section 11.7; ADR-0030).
///
/// Path-safety lives here, never in the extension: every path is resolved
/// against the run's root and rejected if it escapes through `..` or a symlink.
/// The application layer depends on the [HostFileSystem]/[HostShell]/
/// [HostApiFactory] seams; this file is the only place that imports `dart:io`
/// for the host-call channel.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../application/agent/checkpoint_recorder.dart';
import '../../application/host_api.dart';
import '../../application/host_effect_journal.dart';
import '../../application/memory_backend_registry.dart';
import '../../domain/ids.dart';
import '../../domain/memory.dart';
import '../../domain/ports/host_call_port.dart';
import '../../domain/ports/journal_port.dart';
import '../../domain/ports/memory_port.dart';
import '../../domain/ports/transcript_port.dart';

/// Resolves [path] against [root], rejecting any escape.
///
/// The path must not contain a `..` segment and, once resolved (following
/// symlinks), must stay within [root]. A relative [path] is joined to [root];
/// an absolute [path] is used as-is but still confined to [root]. Throws
/// [InvalidPathException] on any escape. The root itself is resolved first, so
/// a symlinked root is handled correctly.
String resolveHostWorkspacePath({required String root, required String path}) {
  if (_hasParentSegment(path)) {
    throw InvalidPathException(path);
  }
  final rootResolved = _canonicalize(root);
  final candidate = path.startsWith('/') ? path : '$rootResolved/$path';
  final resolved = _canonicalize(candidate);
  if (resolved != rootResolved && !resolved.startsWith('$rootResolved/')) {
    throw InvalidPathException(path);
  }
  return resolved;
}

bool _hasParentSegment(String path) {
  for (final segment in path.split(RegExp(r'[/\\]'))) {
    if (segment == '..') return true;
  }
  return false;
}

/// Resolves [path] to an absolute path with symlinks followed.
///
/// `dart:io` has no canonicalize, so a non-existent path is resolved by
/// canonicalizing its nearest existing ancestor and re-appending the missing
/// segments. This is what makes a symlink escape detectable even when the leaf
/// does not exist yet.
String _canonicalize(String path) {
  final file = File(path);
  try {
    return file.resolveSymbolicLinksSync();
  } on FileSystemException {
    final parent = file.parent.path;
    if (parent == path || parent.isEmpty || parent == '.') {
      return file.absolute.path;
    }
    return '${_canonicalize(parent)}/${_basename(path)}';
  }
}

String _basename(String path) {
  final trimmed = path.endsWith('/')
      ? path.substring(0, path.length - 1)
      : path;
  final index = trimmed.lastIndexOf('/');
  return index < 0 ? trimmed : trimmed.substring(index + 1);
}

/// The production [HostFileSystem], confined to [root] (ADR-0030).
///
/// Also a [HostFileWriter] so the checkpoint restorer writes restored bytes
/// back through the same confined path (docs/spec/task-mode.md, section 29.2).
/// A `null` root (a run with no workspace) rejects every operation with
/// [InvalidPathException] rather than failing at construction.
final class DaemonHostFileSystem implements HostFileSystem, HostFileWriter {
  /// Creates the file system rooted at [root], or fail-closed when it is
  /// `null`.
  new(this.root);

  /// The run's workspace root every path is resolved against, or `null` when
  /// the run has no workspace.
  final String? root;

  String _resolve(String path) {
    final root = this.root;
    if (root == null) throw InvalidPathException(path);
    return resolveHostWorkspacePath(root: root, path: path);
  }

  @override
  Future<List<int>> read(String path) => File(_resolve(path)).readAsBytes();

  @override
  Future<void> write(String path, List<int> bytes) =>
      File(_resolve(path)).writeAsBytes(bytes);

  @override
  Future<void> create(String path, List<int> bytes) async {
    final file = File(_resolve(path));
    if (file.existsSync()) {
      throw StateError('file already exists: $path');
    }
    await file.writeAsBytes(bytes);
  }

  @override
  Future<void> delete(String path) => File(_resolve(path)).delete();

  @override
  Future<List<String>> list(String path) async {
    final directory = Directory(_resolve(path));
    final names = <String>[];
    await for (final entity in directory.list()) {
      names.add(_basename(entity.path));
    }
    return names;
  }

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async {
    final directory = Directory(_resolve(path));
    final matches = <Map<String, Object?>>[];
    await for (final entity in directory.list(recursive: true)) {
      if (entity is! File) continue;
      final lines = await entity.readAsLines();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains(query)) {
          matches.add({'path': entity.path, 'line': i + 1, 'text': lines[i]});
        }
      }
    }
    return matches;
  }
}

/// The production [HostFileReader] over a [DaemonHostFileSystem] root, for the
/// checkpoint recorder (docs/spec/task-mode.md, section 29.2).
///
/// A path with no content (a file about to be created, or already gone) yields
/// `null` so the recorder records no file; every other read error propagates so
/// the checkpoint is not silently skipped (fail-closed).
final class DaemonHostFileReader implements HostFileReader {
  /// Creates the reader over [root], or fail-closed when it is `null`.
  new(this.root);

  /// The run's workspace root every path is resolved against, or `null` when
  /// the run has no workspace.
  final String? root;

  @override
  Future<List<int>?> read(String path) async {
    final root = this.root;
    if (root == null) throw InvalidPathException(path);
    try {
      return await DaemonHostFileSystem(root).read(path);
    } on FileSystemException {
      return null;
    }
  }
}

/// The production [HostShell]: runs [argv] without a shell, with a timeout
/// (ADR-0030).
///
/// `Process.start` never invokes a shell, so the argv is passed verbatim. The
/// [timeout] bounds the whole command; on expiry the process is killed and a
/// `timeout` result is returned.
final class ProcessHostShell implements HostShell {
  /// Creates the shell with the given [timeout] (default 30 s).
  const new({this.timeout = const Duration(seconds: 30)});

  /// The maximum wall time a command may run.
  final Duration timeout;

  @override
  Future<Map<String, Object?>> run(List<String> argv) async {
    final process = await Process.start(argv.first, argv.skip(1).toList());
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      return <String, Object?>{
        'exitCode': -1,
        'stdout': await stdoutFuture,
        'stderr': await stderrFuture,
        'timeout': true,
      };
    }
    return <String, Object?>{
      'exitCode': exitCode,
      'stdout': await stdoutFuture,
      'stderr': await stderrFuture,
    };
  }
}

/// The production [HostProcess]: one `dart:io` [Process] per handle, with a
/// single-subscription stdout/stderr listener feeding an internal buffer and an
/// eof flag (ADR-0033).
///
/// [readStdout]/[readStderr] drain up to [maxBytes] from the buffer without
/// awaiting more input: an empty buffer that is not yet at eof yields
/// `{data: [], eof: false}` so the caller polls again. The child environment is
/// exactly [HostProcess.start]'s `env` (`includeParentEnvironment: false`), so
/// no parent variable leaks. [close] kills every spawned process.
final class DaemonHostProcess implements HostProcess {
  /// Creates the process seam.
  new();

  final Map<String, _ProcessEntry> _entries = <String, _ProcessEntry>{};

  @override
  Future<HostProcessHandle> start(
    List<String> argv, {
    Map<String, String> env = const {},
    String? cwd,
  }) async {
    final process = await Process.start(
      argv.first,
      argv.skip(1).toList(),
      environment: env,
      includeParentEnvironment: false,
      workingDirectory: cwd,
    );
    final entry = _ProcessEntry(process);
    _entries[entry.id] = entry;
    return HostProcessHandle(entry.id);
  }

  @override
  Future<void> writeStdin(HostProcessHandle handle, List<int> data) async {
    final entry = _entries[handle.id];
    if (entry == null) {
      throw InvalidRequestException('unknown process ${handle.id}');
    }
    // Serialize add+flush so concurrent writes never overlap the flush window
    // on the shared IOSink (dart:io throws "StreamSink is bound to a stream").
    final previous = entry.writeLock;
    final completer = Completer<void>();
    entry.writeLock = completer.future;
    await previous;
    try {
      entry.process.stdin.add(data);
      await entry.process.stdin.flush();
    } finally {
      completer.complete();
    }
  }

  @override
  Future<HostProcessRead> readStdout(
    HostProcessHandle handle, {
    int maxBytes = 65536,
  }) => _read(handle, maxBytes, stdout: true);

  @override
  Future<HostProcessRead> readStderr(
    HostProcessHandle handle, {
    int maxBytes = 65536,
  }) => _read(handle, maxBytes, stdout: false);

  Future<HostProcessRead> _read(
    HostProcessHandle handle,
    int maxBytes, {
    required bool stdout,
  }) async {
    final entry = _entries[handle.id];
    if (entry == null) {
      throw InvalidRequestException('unknown process ${handle.id}');
    }
    final buffer = stdout ? entry.stdout : entry.stderr;
    final eof = stdout ? entry.stdoutEof : entry.stderrEof;
    final count = buffer.length < maxBytes ? buffer.length : maxBytes;
    final data = count == 0 ? const <int>[] : buffer.sublist(0, count);
    if (count > 0) buffer.removeRange(0, count);
    return HostProcessRead(data, eof && buffer.isEmpty);
  }

  @override
  Future<void> kill(HostProcessHandle handle) async {
    final entry = _entries.remove(handle.id);
    entry?.process.kill(ProcessSignal.sigkill);
  }

  @override
  void close() {
    for (final entry in _entries.values) {
      entry.process.kill(ProcessSignal.sigkill);
    }
    _entries.clear();
  }
}

/// One spawned process and its buffered output (ADR-0033).
final class _ProcessEntry {
  new(Process process) : process = process, id = 'p${_nextId++}' {
    // onDone is authoritative: it fires only after the final chunk is
    // delivered, so eof never overtakes trailing output. The exit code is a
    // fallback for a stream that never closes.
    process.stdout.listen(
      stdout.addAll,
      onDone: () => stdoutEof = true,
      cancelOnError: false,
    );
    process.stderr.listen(
      stderr.addAll,
      onDone: () => stderrEof = true,
      cancelOnError: false,
    );
    unawaited(
      process.exitCode.then((_) {
        stdoutEof = true;
        stderrEof = true;
      }),
    );
  }

  final Process process;
  final List<int> stdout = <int>[];
  final List<int> stderr = <int>[];
  bool stdoutEof = false;
  bool stderrEof = false;

  /// Serializes [DaemonHostProcess.writeStdin] so `add`+`flush` is atomic
  /// with respect to other writes on this handle.
  Future<void> writeLock = Future<void>.value();

  static int _nextId = 0;
  final String id;
}

/// The production [HostHttpClient]: a `dart:io` [HttpClient] (ADR-0033).
///
/// A streamed request ([HostHttpClient.request] with `stream: true`) returns
/// once the response headers arrive and buffers the body for [readBody]; a
/// non-streamed request buffers the whole body before returning. [readBody]
/// drains up to [maxBytes] without awaiting more input, mirroring
/// [DaemonHostProcess]. [closeAll] closes every open response and the client.
final class DaemonHostHttpClient implements HostHttpClient {
  /// Creates the HTTP client seam.
  new() : _client = null;

  /// Creates the seam over an existing [HttpClient], for tests.
  static DaemonHostHttpClient withClient(HttpClient client) =>
      DaemonHostHttpClient().._client = client;

  HttpClient? _client;

  final Map<String, _HttpEntry> _entries = <String, _HttpEntry>{};

  HttpClient _httpClient() => _client ?? HttpClient();

  @override
  Future<({HostHttpHandle handle, HostHttpResponse response})> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
  }) async {
    final client = _httpClient();
    final request = await client.openUrl(method, uri);
    headers?.forEach(request.headers.set);
    if (body != null) request.add(body);
    final response = await request.close();
    final entry = _HttpEntry(response);
    _entries[entry.id] = entry;
    if (stream) {
      entry.startBuffering();
    } else {
      await entry.bufferRemaining();
    }
    final headerMap = <String, String>{};
    response.headers.forEach((name, values) {
      headerMap[name.toLowerCase()] = values.join(', ');
    });
    return (
      handle: HostHttpHandle(entry.id),
      response: HostHttpResponse(response.statusCode, headerMap),
    );
  }

  @override
  Future<HostHttpRead> readBody(
    HostHttpHandle handle, {
    int maxBytes = 65536,
  }) async {
    final entry = _entries[handle.id];
    if (entry == null) {
      throw InvalidRequestException('unknown http handle ${handle.id}');
    }
    final count = entry.buffer.length < maxBytes
        ? entry.buffer.length
        : maxBytes;
    final data = count == 0 ? const <int>[] : entry.buffer.sublist(0, count);
    if (count > 0) entry.buffer.removeRange(0, count);
    return HostHttpRead(data, entry.eof && entry.buffer.isEmpty);
  }

  @override
  Future<void> close(HostHttpHandle handle) async {
    final entry = _entries.remove(handle.id);
    await entry?.close();
  }

  @override
  void closeAll() {
    for (final entry in _entries.values) {
      unawaited(entry.close());
    }
    _entries.clear();
    _client?.close();
  }
}

/// One in-flight HTTP response and its body buffer (ADR-0033).
///
/// A streamed response keeps a background subscription that appends to
/// [buffer] and sets [eof] on done, so [DaemonHostHttpClient.readBody] drains
/// without ever awaiting the socket.
final class _HttpEntry {
  new(this.response);

  final HttpClientResponse response;
  final List<int> buffer = <int>[];
  bool eof = false;
  StreamSubscription<List<int>>? _subscription;
  static int _nextId = 0;
  final String id = 'n${_nextId++}';

  /// Buffers the whole remaining body (non-streamed request).
  Future<void> bufferRemaining() async {
    await response.forEach(buffer.addAll);
    eof = true;
  }

  /// Starts buffering the body in the background (streamed request).
  void startBuffering() {
    _subscription = response.listen(
      buffer.addAll,
      onDone: () => eof = true,
      onError: (_) => eof = true,
      cancelOnError: true,
    );
  }

  Future<void> close() async {
    await _subscription?.cancel();
    await closeResponse();
  }

  /// Closes the underlying socket, if still attached.
  Future<void> closeResponse() async {
    final socket = await response.detachSocket();
    unawaited(socket.close());
  }
}

/// The production [HostApiFactory]: builds a per-extension [HostApi] over a
/// `dart:io`-backed file system rooted at [root] (ADR-0030).
///
/// When [transcript] and [runId] are given, the built [HostApi] journals every
/// mutating host operation and takes a [StoreCheckpointRecorder] checkpoint
/// before a write-class effect, so a `task` run creates a checkpoint before the
/// file changes and the daemon's `RunView.changedFiles` is built from the
/// journal (docs/spec/task-mode.md, section 29.2). A `null` store or run id
/// leaves the host-calls un-journalled (a chat run or a test). A `null` [root]
/// (a run with no workspace) builds a fail-closed file system that rejects
/// every path.
final class DaemonHostApiFactory implements HostApiFactory {
  /// Creates the factory over the host seams and the run [root].
  new({
    required this.root,
    required this.secrets,
    required this.net,
    required this.memory,
    required this.journal,
    this.shell = const ProcessHostShell(),
    this.process,
    this.http,
    this.transcript,
    this.runId,
    this.shellAllowlist = const [],
  });

  /// The run's workspace root, or `null` when the run has no workspace.
  final String? root;
  final SecretStore secrets;
  final HostNet net;
  final MemoryPort memory;
  final JournalPort journal;
  final HostShell shell;
  final HostProcess? process;
  final HostHttpClient? http;

  /// The transcript, artifact, and checkpoint store the recorder writes to, or
  /// `null` when the run has no checkpoint seam.
  final TranscriptPort? transcript;

  /// The run the host-calls belong to, or `null` when they are not journalled.
  final RunId? runId;

  /// The argv prefixes `shellRun` may run (section 29.1). An empty list
  /// disables shell: the host rejects every command.
  final List<List<String>> shellAllowlist;

  @override
  HostApi build(String extensionId, EffectiveApproval approval) {
    final store = transcript;
    return HostApi(
      permissions: approval.permissions,
      extensionId: extensionId,
      secrets: secrets,
      files: DaemonHostFileSystem(root),
      net: net,
      memory: memory,
      journal: journal,
      shell: shell,
      shellAllowlist: shellAllowlist,
      process: process ?? DaemonHostProcess(),
      http: http ?? DaemonHostHttpClient(),
      artifacts: store == null
          ? const _NoArtifactStore()
          : _TranscriptArtifactStore(store),
      hostEffects: _buildEffects(),
    );
  }

  HostEffectJournal? _buildEffects() {
    final store = transcript;
    final id = runId;
    if (store == null || id == null) return null;
    return HostEffectJournal(
      journal,
      id,
      checkpoints: StoreCheckpointRecorder(
        store: store,
        runId: id,
        reader: DaemonHostFileReader(root),
      ),
    );
  }
}

/// The fail-closed [SecretStore] a production run gets until a real store is
/// wired: every name resolves to `null` (ADR-0030).
final class FailClosedSecretStore implements SecretStore {
  /// Creates the store.
  const new();

  @override
  Future<String?> read(String name) async => null;
}

/// The fail-closed [HostNet] a production run gets until a real client is
/// wired: every GET is refused (ADR-0030).
final class FailClosedHostNet implements HostNet {
  /// Creates the client.
  const new();

  @override
  Future<String> get(Uri uri) =>
      Future.error(const InvalidRequestException('no net configured'));
}

/// The fail-closed [MemoryPort] a production run gets until a memory backend is
/// wired: every operation is refused (docs/spec/extensions.md, section 11.6).
final class FailClosedMemoryPort implements MemoryPort {
  /// Creates the port.
  const new();

  @override
  Future<MemoryId> store(
    MemoryDraft draft, {
    required RunId? runId,
    required bool untrusted,
  }) => Future.error(const MemoryBackendUnavailable('no memory backend'));

  @override
  Future<List<MemoryEntry>> recall(MemoryQuery query) =>
      Future.error(const MemoryBackendUnavailable('no memory backend'));

  @override
  Future<void> forget(MemoryId id) =>
      Future.error(const MemoryBackendUnavailable('no memory backend'));
}

/// A [HostShell] that records the argv a [HostApi] would run, for tests.
///
/// Not exported from the barrel; the core tests construct it directly.
final class RecordingHostShell implements HostShell {
  /// The argvs passed to [run].
  final List<List<String>> calls = <List<String>>[];

  /// The result [run] returns.
  final Map<String, Object?> result;

  /// Creates the shell returning [result] (default `{exitCode: 0}`).
  new({this.result = const {'exitCode': 0, 'stdout': ''}});

  @override
  Future<Map<String, Object?>> run(List<String> argv) async {
    calls.add(List.of(argv));
    return result;
  }
}

/// A [HostFileSystem] over fixed maps, for tests.
///
/// Not exported from the barrel; the core tests construct it directly.
final class RecordingHostFileSystem implements HostFileSystem {
  new({Map<String, List<int>>? files})
    : _files = <String, List<int>>{...?files};

  final Map<String, List<int>> _files;
  final List<String> reads = <String>[];
  final List<String> writes = <String>[];
  final List<String> creates = <String>[];
  final List<String> deletes = <String>[];

  @override
  Future<List<int>> read(String path) async {
    reads.add(path);
    return _files[path] ?? const [];
  }

  @override
  Future<void> write(String path, List<int> bytes) async {
    writes.add(path);
    _files[path] = bytes;
  }

  @override
  Future<void> create(String path, List<int> bytes) async {
    creates.add(path);
    _files[path] = bytes;
  }

  @override
  Future<void> delete(String path) async {
    deletes.add(path);
    _files.remove(path);
  }

  @override
  Future<List<String>> list(String path) async => _files.keys.toList();

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      const [];
}

/// A [HostArtifactStore] backed by the run's [TranscriptPort] artifact store
/// (docs/spec/storage.md, section 15.6).
final class _TranscriptArtifactStore implements HostArtifactStore {
  new(this._store);

  final TranscriptPort _store;

  @override
  Future<Map<String, Object?>> put(List<int> content) async {
    final ref = await _store.putArtifact(content);
    return {'sha256': ref.sha256, 'size': ref.size};
  }
}

/// A [HostArtifactStore] used when a run has no transcript seam: every write is
/// refused so binary output is never silently dropped.
final class _NoArtifactStore implements HostArtifactStore {
  const new();

  @override
  Future<Map<String, Object?>> put(List<int> content) => Future.error(
    const InvalidRequestException('no artifact store configured'),
  );
}

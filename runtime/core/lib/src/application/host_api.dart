// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../domain/host_effect.dart';
import '../domain/ids.dart';
import '../domain/memory.dart';
import '../domain/ports/host_call_port.dart';
import '../domain/ports/journal_port.dart';
import '../domain/ports/memory_port.dart';
import 'host_effect_journal.dart';

/// The permissions an extension may exercise, computed once at load as the
/// intersection `manifest.permissions ∩ extensions/<id>.yaml`
/// (docs/spec/extensions.md, section 11.4).
///
/// The owner-approval loader (M5 Step 9) builds this set; until then the
/// composition root passes it to [HostApi] directly. The set is the only
/// source of truth: the host never trusts a permission claim carried by the
/// extension itself.
final class EffectivePermissions(
  /// The granted permission strings, for example `net:api.open-meteo.com`.
  final Set<String> granted,
) {
  /// Whether [permission] is in the effective set.
  bool grants(String permission) => granted.contains(permission);

  /// Whether any granted `host.fs:<root>` is a subtree of [path].
  ///
  /// A grant of `host.fs:/data` covers `/data` and everything under it, but not
  /// a sibling such as `/data2`: the match is on a `/` boundary (ADR-0030).
  bool grantsFs(String path) {
    for (final permission in granted) {
      if (!permission.startsWith(_fsPrefix)) continue;
      final root = permission.substring(_fsPrefix.length);
      if (_isSubtree(root, path)) return true;
    }
    return false;
  }

  static const _fsPrefix = 'host.fs:';

  static bool _isSubtree(String root, String path) {
    final normalizedRoot = _trimTrailingSlash(root);
    if (path == normalizedRoot) return true;
    return path.startsWith('$normalizedRoot/');
  }

  static String _trimTrailingSlash(String value) =>
      value.length > 1 && value.endsWith('/')
      ? value.substring(0, value.length - 1)
      : value;
}

/// The effective grant for one loaded extension, computed by the owner-approval
/// loader (M5 Step 9) as the intersection of the manifest and
/// `extensions/<id>.yaml`.
///
/// [permissions] is the set [HostApi] checks on every call; [observes] and
/// [skills] are the granted `StateTopic` and skill names the observation wiring
/// (Step 12) and `skill.load` (Step 15) gate on.
final class EffectiveApproval(
  /// The effective permission set.
  final EffectivePermissions permissions,

  /// The granted `StateTopic` names.
  final Set<String> observes,

  /// The granted skill names.
  final Set<String> skills,
) {
  /// The default deny: no permission, topic, or skill.
  static EffectiveApproval none() => EffectiveApproval(
    EffectivePermissions(const <String>{}),
    const <String>{},
    const <String>{},
  );
}

/// Reads the owner approval for a loaded extension
/// (docs/spec/extensions.md, section 11.4).
///
/// Seam: the `dart:io`-backed implementation lives in the infrastructure layer
/// (M5 Step 9); the application layer depends on this port so the bloc never
/// imports `dart:io`.
abstract interface class ApprovalReader {
  /// Returns the effective grant of [manifest], defaulting to
  /// [EffectiveApproval.none] when the owner has not approved the extension.
  EffectiveApproval read(ExtensionManifest manifest);
}

/// Thrown when the host refuses an extension host-call because the effective
/// permission set does not grant the permission the operation needs
/// (docs/spec/extensions.md, section 11.4).
///
/// The transport layer maps this to a `host.error` frame with code `forbidden`;
/// the denied call never reaches the effect.
final class HostCallForbidden implements Exception {
  /// Creates the refusal for the missing [permission].
  const new(this.permission);

  /// The permission that was required and missing.
  final String permission;

  @override
  String toString() => 'HostCallForbidden($permission)';
}

/// Thrown when a host file-system path is not confined to the run's roots: it
/// contains a `..` segment or resolves (through a symlink) outside the root
/// (ADR-0030).
///
/// The transport maps this to a `host.error` frame with code `invalid_path`.
final class InvalidPathException implements Exception {
  /// Creates the rejection for the offending [path].
  const new(this.path);

  /// The path that was rejected.
  final String path;

  @override
  String toString() => 'InvalidPathException($path)';
}

/// Thrown when a host-call request is malformed, for example an unknown
/// operation (ADR-0030).
///
/// The transport maps this to a `host.error` frame with code `invalid_request`.
final class InvalidRequestException implements Exception {
  /// Creates the rejection with the [message].
  const new(this.message);

  /// Why the request was rejected.
  final String message;

  @override
  String toString() => 'InvalidRequestException($message)';
}

/// Thrown when a `shell` host-call is rejected before it runs: the argv is not
/// a bare argument vector or contains a shell metacharacter (ADR-0030).
///
/// The transport maps this to a `host.error` frame with code `invalid_request`.
final class ShellRejectedException implements Exception {
  /// Creates the rejection with the [message].
  const new(this.message);

  /// Why the command was rejected.
  final String message;

  @override
  String toString() => 'ShellRejectedException($message)';
}

/// Resolves a named secret to its value.
///
/// Seam: the production store reads from the owner's configuration
/// (`${env:NAME}` resolution) or the OS keyring; it is wired by the
/// composition root. [read] returns `null` when no secret of that name exists.
abstract interface class SecretStore {
  /// Returns the value of the secret named [name], or `null` if none exists.
  Future<String?> read(String name);
}

/// File-system access the host performs on behalf of an extension.
///
/// Seam: the production implementation is backed by `dart:io` and confined to
/// the run's roots; it is wired by the composition root and rejects any path
/// that escapes those roots (ADR-0030).
abstract interface class HostFileSystem {
  /// Returns the bytes of the file at [path].
  Future<List<int>> read(String path);

  /// Overwrites the file at [path] with [bytes].
  Future<void> write(String path, List<int> bytes);

  /// Creates the file at [path] with [bytes]; never overwrites an existing one.
  Future<void> create(String path, List<int> bytes);

  /// Deletes the file at [path].
  Future<void> delete(String path);

  /// Lists the entry names under the directory [path].
  Future<List<String>> list(String path);

  /// Searches the files under [path] for [query], returning one JSON object per
  /// match (`path`, `line`, `text`).
  Future<List<Map<String, Object?>>> search(String path, String query);
}

/// Network access the host performs on behalf of an extension.
///
/// Seam: the production implementation performs the HTTP request; it is wired
/// by the composition root. [get] returns the response body.
abstract interface class HostNet {
  /// Performs a GET for [uri] and returns the response body.
  Future<String> get(Uri uri);
}

/// Runs a command as an argument vector, without a shell (ADR-0030).
///
/// Seam: the production implementation is backed by `dart:io` `Process.start`
/// with a timeout; it is wired by the composition root. The result is a
/// JSON-native map (`exitCode`, `stdout`, `stderr`).
abstract interface class HostShell {
  /// Runs [argv] and returns its result.
  Future<Map<String, Object?>> run(List<String> argv);
}

/// Builds a per-extension [HostApi] over the extension's effective grant
/// (ADR-0030).
///
/// Application port: the composition root wires a `dart:io`-backed
/// implementation; the [ExtensionsBloc] calls [build] once per loaded extension
/// and attaches the result to the extension's transport. Default is fail-closed:
/// without a factory no host-call is served.
abstract interface class HostApiFactory {
  /// Builds the host API for [extensionId] over [approval].
  HostApi build(String extensionId, EffectiveApproval approval);
}

/// The host-side API that services an extension's host-calls, checking the
/// required permission on every invocation (docs/spec/extensions.md, section
/// 11.4; ADR-0030).
///
/// The host constructs one [HostApi] per loaded extension, over that
/// extension's [EffectivePermissions]. Each operation resolves the permission
/// it needs and checks it against the effective set before the effect runs; a
/// denied call is journalled as a denied host-call and throws
/// [HostCallForbidden] without reaching the effect. File-system permissions are
/// subtree grants: `host.fs:/data` covers everything under `/data` on a `/`
/// boundary.
///
/// Secrets never enter the model context: [secret] returns the value only to
/// the calling extension, and no operation places a secret into a
/// model-visible value.
final class HostApi implements HostCallPort {
  /// Creates the API for the extension identified by [extensionId].
  new({
    required this.permissions,
    required this.extensionId,
    required this.secrets,
    required this.files,
    required this.net,
    required this.memory,
    required this.journal,
    this.shell = const _FailClosedShell(),
    this.hostEffects,
  });

  /// The effective permission set, fixed at load.
  final EffectivePermissions permissions;

  /// The calling extension's identifier, used in denied-call journal records.
  final String extensionId;

  /// Resolves secrets for [secret].
  final SecretStore secrets;

  /// File-system access for the file operations.
  final HostFileSystem files;

  /// Network access for [netGet].
  final HostNet net;

  /// Memory access for [memoryStore] and [memoryRecall].
  final MemoryPort memory;

  /// The journal that records denied host-calls.
  final JournalPort journal;

  /// Runs `shell` commands (ADR-0030). Defaults to fail-closed.
  final HostShell shell;

  /// Journals each mutating operation before it runs (invariant 5), or `null`
  /// when the extension's host-calls are not journalled (a test or a run
  /// without the task seam).
  ///
  /// When set, a mutating operation writes its host-effect record (and, for a
  /// write-class op, takes a checkpoint) before the effect; a journaling
  /// failure aborts the effect (fail-closed).
  final HostEffectJournal? hostEffects;

  /// Returns the secret named [name] to the caller.
  ///
  /// Requires `host.secret:<name>`. The value is returned only to the calling
  /// extension and never enters the model context.
  Future<String> secret(String name) async {
    final permission = 'host.secret:$name';
    await _authorize('secret', permission);
    final value = await secrets.read(name);
    if (value == null) {
      throw StateError('no secret named $name');
    }
    return value;
  }

  /// Returns the text of the file at [path].
  ///
  /// Requires a `host.fs:<root>` grant covering [path].
  Future<String> readText(String path) async {
    await _authorizeFs('readText', path);
    return utf8.decode(await files.read(path));
  }

  /// Returns the bytes of the file at [path].
  ///
  /// Requires a `host.fs:<root>` grant covering [path].
  Future<List<int>> readFile(String path) async {
    await _authorizeFs('readFile', path);
    return await files.read(path);
  }

  /// Overwrites the file at [path] with [content].
  ///
  /// Requires a `host.fs:<root>` grant covering [path]. The write is journalled
  /// (and a checkpoint is taken) before the file changes; if journaling fails
  /// the file is untouched.
  Future<void> writeText(String path, String content) async {
    await _authorizeFs('writeText', path);
    await _recordWrite(HostEffectOp.write, path);
    await files.write(path, utf8.encode(content));
  }

  /// Writes [bytes] to the file at [path].
  ///
  /// Requires a `host.fs:<root>` grant covering [path]. The write is journalled
  /// (and a checkpoint is taken) before the file changes; if journaling fails
  /// the file is untouched.
  Future<void> writeFile(String path, List<int> bytes) async {
    await _authorizeFs('writeFile', path);
    await _recordWrite(HostEffectOp.write, path);
    await files.write(path, bytes);
  }

  /// Creates the file at [path] with [content]; never overwrites an existing
  /// file.
  ///
  /// Requires a `host.fs:<root>` grant covering [path]. The create is journalled
  /// (and a checkpoint is taken) before the file appears.
  Future<void> createText(String path, String content) async {
    await _authorizeFs('createText', path);
    await _recordWrite(HostEffectOp.create, path);
    await files.create(path, utf8.encode(content));
  }

  /// Deletes the file at [path].
  ///
  /// Requires a `host.fs:<root>` grant covering [path]. The delete is journalled
  /// (and a checkpoint is taken) before the file is removed.
  Future<void> delete(String path) async {
    await _authorizeFs('delete', path);
    await _recordWrite(HostEffectOp.delete, path);
    await files.delete(path);
  }

  /// Lists the entry names under the directory [path].
  ///
  /// Requires a `host.fs:<root>` grant covering [path].
  Future<List<String>> list(String path) async {
    await _authorizeFs('list', path);
    return await files.list(path);
  }

  /// Searches the files under [path] for [query].
  ///
  /// Requires a `host.fs:<root>` grant covering [path].
  Future<List<Map<String, Object?>>> search(String path, String query) async {
    await _authorizeFs('search', path);
    return await files.search(path, query);
  }

  /// Runs [argv] as a command without a shell.
  ///
  /// Requires `host.shell`. The command is always destructive: it is journalled
  /// as a [Risk.destructive] host effect before it runs and takes no checkpoint
  /// (the allowlist/risk-downgrade is deferred, ADR-0030). The argv must be a
  /// bare argument vector with no shell metacharacters; a violation throws
  /// [ShellRejectedException] before the effect.
  Future<Map<String, Object?>> shellRun(List<String> argv) async {
    const permission = 'host.shell';
    await _authorize('shell', permission);
    _validateArgv(argv);
    final effects = hostEffects;
    if (effects != null) {
      await effects.record(
        op: HostEffectOp.shell,
        path: argv.join(' '),
        risk: Risk.destructive,
      );
    }
    return await shell.run(List.unmodifiable(argv));
  }

  /// Stores a memory [draft] and returns its identifier.
  ///
  /// Requires `host.memory.write`.
  Future<MemoryId> memoryStore(
    MemoryDraft draft, {
    required RunId? runId,
    required bool untrusted,
  }) async {
    const permission = 'host.memory.write';
    await _authorize('memoryStore', permission);
    return await memory.store(draft, runId: runId, untrusted: untrusted);
  }

  /// Returns memory entries matching [query].
  ///
  /// Requires `host.memory.read`.
  Future<List<MemoryEntry>> memoryRecall(MemoryQuery query) async {
    const permission = 'host.memory.read';
    await _authorize('memoryRecall', permission);
    return await memory.recall(query);
  }

  /// Performs a GET for [uri] and returns the response body.
  ///
  /// Requires `net:<host>` for the exact host of [uri], with no wildcard: a
  /// subdomain or any other host is a different permission and is denied.
  Future<String> netGet(Uri uri) async {
    final permission = 'net:${uri.host}';
    await _authorize('netGet', permission);
    return await net.get(uri);
  }

  @override
  Future<Object?> dispatch(String op, Map<String, Object?> args) async {
    switch (op) {
      case 'read':
        return await readText(_arg(args, 'path'));
      case 'write':
        await writeText(_arg(args, 'path'), _arg(args, 'content'));
        return null;
      case 'create':
        await createText(_arg(args, 'path'), _arg(args, 'content'));
        return null;
      case 'delete':
        await delete(_arg(args, 'path'));
        return null;
      case 'list':
        return await list(_arg(args, 'path'));
      case 'search':
        return await search(_arg(args, 'path'), _arg(args, 'query'));
      case 'shell':
        return await shellRun(_stringList(args['argv']));
      case 'secret':
        return await secret(_arg(args, 'name'));
      case 'netGet':
        return await netGet(Uri.parse(_arg(args, 'uri')));
      case 'memoryStore':
        final id = await memoryStore(
          _draft(args['draft']),
          runId: null,
          untrusted: false,
        );
        return id.value;
      case 'memoryRecall':
        final entries = await memoryRecall(
          MemoryQuery.text(_arg(args, 'query')),
        );
        return [for (final entry in entries) _entryToJson(entry)];
      default:
        throw InvalidRequestException('unknown host op $op');
    }
  }

  Future<void> _recordWrite(HostEffectOp op, String path) async {
    final effects = hostEffects;
    if (effects == null) return;
    await effects.record(op: op, path: path, risk: Risk.write);
  }

  /// Checks [permission] for [operation], journaling and throwing
  /// [HostCallForbidden] when the effective set does not grant it.
  Future<void> _authorize(String operation, String permission) async {
    if (permissions.grants(permission)) return;
    await journal.hostCallDenied(extensionId, operation, permission);
    throw HostCallForbidden(permission);
  }

  /// Checks a `host.fs:<root>` subtree grant covering [path] for [operation].
  Future<void> _authorizeFs(String operation, String path) async {
    if (permissions.grantsFs(path)) return;
    final permission = 'host.fs:$path';
    await journal.hostCallDenied(extensionId, operation, permission);
    throw HostCallForbidden(permission);
  }

  static String _arg(Map<String, Object?> args, String key) {
    final value = args[key];
    if (value is! String) {
      throw InvalidRequestException('missing string arg $key');
    }
    return value;
  }

  static List<String> _stringList(Object? value) {
    if (value is! List) {
      throw const InvalidRequestException('missing argv');
    }
    return value.cast<String>();
  }

  static MemoryDraft _draft(Object? value) {
    if (value is! Map) {
      throw const InvalidRequestException('missing draft');
    }
    final text = value['text'];
    if (text is! String) {
      throw const InvalidRequestException('draft.text must be a string');
    }
    final tags = value['tags'];
    return MemoryDraft(
      text,
      tags is List ? tags.cast<String>().toSet() : const <String>{},
    );
  }

  static Map<String, Object?> _entryToJson(MemoryEntry entry) => {
    'id': entry.id.value,
    'text': entry.text,
    'source': entry.source.name,
    'createdAt': entry.createdAt.toIso8601String(),
    'runId': entry.runId?.value,
    'tags': entry.tags.toList(),
    'untrusted': entry.untrusted,
  };

  /// Rejects an argv that is not a bare argument vector.
  ///
  /// The command runs without a shell, so metacharacters are never interpreted;
  /// rejecting them is defense-in-depth against a caller that assumes a shell
  /// (ADR-0030).
  static void _validateArgv(List<String> argv) {
    if (argv.isEmpty || argv.first.trim().isEmpty) {
      throw const ShellRejectedException('empty argv');
    }
    for (final arg in argv) {
      if (_shellMetacharacters.hasMatch(arg)) {
        throw ShellRejectedException('metacharacter in argv: $arg');
      }
    }
  }

  static final RegExp _shellMetacharacters = RegExp(r'[;&|$`<>\n\r]');
}

/// Fail-closed [HostShell]: a run without a wired shell refuses every command.
final class _FailClosedShell implements HostShell {
  const new();

  @override
  Future<Map<String, Object?>> run(List<String> argv) =>
      Future.error(const ShellRejectedException('no shell configured'));
}

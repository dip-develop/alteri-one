// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_ext_workspace/alteri_one_ext_workspace.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';
import 'package:test/test.dart';

/// An in-memory [HostClient] that records every call.
///
/// The workspace extension must reach the file system only through the host, so
/// the fake is the whole file system the tests see: it never touches `dart:io`.
final class _FakeHostClient implements HostClient {
  final Map<String, String> files = {};
  final List<String> writes = [];
  final List<String> creates = [];
  final List<String> deletes = [];
  final List<List<String>> shellCalls = [];

  /// When set, [search] returns this list instead of scanning [files].
  List<Map<String, Object?>>? searchResult;

  /// When set, [create] throws this instead of writing (host-side no-overwrite).
  Object? createError;

  @override
  Future<String> read(String path) async {
    final content = files[path];
    if (content == null) {
      throw HostCallException('invalid_path', 'no file at $path');
    }
    return content;
  }

  @override
  Future<void> write(String path, String content) async {
    writes.add(path);
    files[path] = content;
  }

  @override
  Future<void> create(String path, String content) async {
    creates.add(path);
    final error = createError;
    if (error != null) throw error;
    files[path] = content;
  }

  @override
  Future<void> delete(String path) async {
    deletes.add(path);
    files.remove(path);
  }

  @override
  Future<List<String>> list(String path) async => files.keys.toList();

  @override
  Future<List<Map<String, Object?>>> search(String path, String query) async =>
      searchResult ?? const [];

  @override
  Future<Map<String, Object?>> shell(List<String> argv) async {
    shellCalls.add(List.of(argv));
    return {'exitCode': 0, 'stdout': '', 'stderr': ''};
  }

  @override
  Future<String> secret(String name) => throw UnimplementedError();

  @override
  Future<String> netGet(String uri) => throw UnimplementedError();

  @override
  Future<String> memoryStore(Map<String, Object?> draft) =>
      throw UnimplementedError();

  @override
  Future<List<Map<String, Object?>>> memoryRecall(String query) =>
      throw UnimplementedError();

  @override
  Future<Map<String, Object?>> artifactStore(List<int> data) =>
      throw UnimplementedError();

  @override
  Future<ProcessHandle> processStart(
    List<String> argv, {
    String? id,
    List<String> envAllow = const [],
    String? cwd,
  }) => throw UnimplementedError();

  @override
  Future<void> processWriteStdin(ProcessHandle handle, List<int> data) =>
      throw UnimplementedError();

  @override
  Future<ProcessRead> processReadStdout(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => throw UnimplementedError();

  @override
  Future<ProcessRead> processReadStderr(
    ProcessHandle handle, {
    int maxBytes = 65536,
  }) => throw UnimplementedError();

  @override
  Future<void> processKill(ProcessHandle handle) => throw UnimplementedError();

  @override
  Future<({NetHandle handle, NetResponse response})> netRequest(
    String method,
    String url, {
    Map<String, String>? headers,
    List<int>? body,
    bool stream = false,
    String? id,
  }) => throw UnimplementedError();

  @override
  Future<NetRead> netReadBody(NetHandle handle, {int maxBytes = 65536}) =>
      throw UnimplementedError();

  @override
  Future<void> netClose(NetHandle handle) => throw UnimplementedError();
}

/// An [ExtensionContext] that records registrations and exposes a [host].
final class _RecordingContext(@override final HostClient host)
    implements ExtensionContext {
  final Map<String, ToolHandler> tools = {};
  final Map<String, ToolSpec> specs = {};

  @override
  void tool(ToolSpec spec, ToolHandler handler) {
    tools[spec.name] = handler;
    specs[spec.name] = spec;
  }

  @override
  void observe(StateTopic topic, OnEvent handler) {}

  @override
  void provideMemoryBackend(MemoryBackendHandle backend) {}

  @override
  String? workspaceRoot() => null;

  @override
  Object? config(String block) => null;
}

void main() {
  late _FakeHostClient host;
  late _RecordingContext ctx;

  setUp(() {
    host = _FakeHostClient();
    ctx = _RecordingContext(host);
    const WorkspaceExtension().register(ctx);
  });

  group('registration', () {
    test('registers the eight workspace tools', () {
      expect(ctx.tools.keys, [
        'list',
        'read',
        'search',
        'patch',
        'write',
        'create',
        'delete',
        'shell',
      ]);
    });

    test('llm names are workspace__<name>', () {
      for (final spec in ctx.specs.values) {
        expect(spec.llmName, 'workspace__${spec.name}');
      }
    });

    test('risks match section 29.1', () {
      expect(ctx.specs['list']!.risk, Risk.read);
      expect(ctx.specs['read']!.risk, Risk.read);
      expect(ctx.specs['search']!.risk, Risk.read);
      expect(ctx.specs['patch']!.risk, Risk.write);
      expect(ctx.specs['write']!.risk, Risk.write);
      expect(ctx.specs['create']!.risk, Risk.write);
      expect(ctx.specs['delete']!.risk, Risk.destructive);
      expect(ctx.specs['shell']!.risk, Risk.destructive);
    });

    test('read and search are untrustedOutput (default true)', () {
      expect(ctx.specs['read']!.untrustedOutput, isTrue);
      expect(ctx.specs['search']!.untrustedOutput, isTrue);
      expect(ctx.specs['list']!.untrustedOutput, isTrue);
    });
  });

  group('list', () {
    test('returns the entries the host reports', () async {
      host.files['a.txt'] = 'a';
      host.files['b.txt'] = 'b';
      final Object? output = await ctx.tools['list']!({'path': '/w'});

      expect(output, {
        'path': '/w',
        'entries': ['a.txt', 'b.txt'],
      });
    });
  });

  group('read', () {
    test('returns the file content from the host', () async {
      host.files['/w/a.txt'] = 'hello';
      final Object? output = await ctx.tools['read']!({'path': '/w/a.txt'});

      expect(output, {'path': '/w/a.txt', 'content': 'hello'});
    });
  });

  group('search', () {
    test('returns the host matches', () async {
      host.searchResult = [
        {'path': '/w/a.txt', 'line': 1, 'text': 'hello'},
      ];
      final Object? output = await ctx.tools['search']!({
        'path': '/w',
        'query': 'hello',
      });

      expect(output, {
        'path': '/w',
        'query': 'hello',
        'matches': [
          {'path': '/w/a.txt', 'line': 1, 'text': 'hello'},
        ],
      });
    });
  });

  group('patch', () {
    test('replaces the single match and writes', () async {
      host.files['/w/a.txt'] = 'foo bar foo';
      final Object? output = await ctx.tools['patch']!({
        'path': '/w/a.txt',
        'old': 'bar',
        'new': 'baz',
      });

      expect(output, {'path': '/w/a.txt', 'patched': true, 'matchCount': 1});
      expect(host.files['/w/a.txt'], 'foo baz foo');
      expect(host.writes, ['/w/a.txt']);
    });

    test('zero matches: no write, matchCount 0', () async {
      host.files['/w/a.txt'] = 'foo bar';
      final Object? output = await ctx.tools['patch']!({
        'path': '/w/a.txt',
        'old': 'missing',
        'new': 'x',
      });

      expect(output, {'path': '/w/a.txt', 'patched': false, 'matchCount': 0});
      expect(host.writes, isEmpty);
      expect(host.files['/w/a.txt'], 'foo bar');
    });

    test('several matches: no write, matchCount > 1', () async {
      host.files['/w/a.txt'] = 'foo foo foo';
      final Object? output = await ctx.tools['patch']!({
        'path': '/w/a.txt',
        'old': 'foo',
        'new': 'bar',
      });

      expect(output, {'path': '/w/a.txt', 'patched': false, 'matchCount': 3});
      expect(host.writes, isEmpty);
      expect(host.files['/w/a.txt'], 'foo foo foo');
    });

    test('an empty old is rejected as zero matches, not a write', () async {
      host.files['/w/a.txt'] = 'anything';
      final Object? output = await ctx.tools['patch']!({
        'path': '/w/a.txt',
        'old': '',
        'new': 'x',
      });

      final result = output as Map<String, Object?>;
      expect(result['patched'], isFalse);
      expect(result['matchCount'], 0);
      expect(host.writes, isEmpty);
    });
  });

  group('write', () {
    test('writes the whole file through the host', () async {
      final Object? output = await ctx.tools['write']!({
        'path': '/w/a.txt',
        'content': 'new content',
      });

      expect(output, {'path': '/w/a.txt', 'written': true});
      expect(host.files['/w/a.txt'], 'new content');
    });
  });

  group('create', () {
    test('creates through the host (never overwrites is host-side)', () async {
      final Object? output = await ctx.tools['create']!({
        'path': '/w/new.txt',
        'content': 'fresh',
      });

      expect(output, {'path': '/w/new.txt', 'created': true});
      expect(host.creates, ['/w/new.txt']);
      expect(host.files['/w/new.txt'], 'fresh');
    });

    test('propagates the host no-overwrite error', () async {
      host.createError = const HostCallException('failed', 'file exists');
      expect(
        () => ctx.tools['create']!({'path': '/w/a.txt', 'content': 'x'}),
        throwsA(isA<HostCallException>()),
      );
    });
  });

  group('delete', () {
    test('deletes through the host', () async {
      host.files['/w/a.txt'] = 'x';
      final Object? output = await ctx.tools['delete']!({'path': '/w/a.txt'});

      expect(output, {'path': '/w/a.txt', 'deleted': true});
      expect(host.deletes, ['/w/a.txt']);
      expect(host.files.containsKey('/w/a.txt'), isFalse);
    });
  });

  group('shell', () {
    test('passes argv through to the host without a shell', () async {
      final Object? output = await ctx.tools['shell']!({
        'argv': ['dart', 'analyze'],
      });

      expect(host.shellCalls, [
        ['dart', 'analyze'],
      ]);
      expect(output, {'exitCode': 0, 'stdout': '', 'stderr': ''});
    });

    test('rejects a non-list argv', () async {
      expect(
        () => ctx.tools['shell']!({'argv': 'dart analyze'}),
        throwsA(isA<FormatException>()),
      );
      expect(host.shellCalls, isEmpty);
    });
  });

  group('input validation', () {
    test('a missing path is rejected', () async {
      expect(() => ctx.tools['read']!({}), throwsA(isA<FormatException>()));
    });

    test('a non-string content is rejected', () async {
      expect(
        () => ctx.tools['write']!({'path': '/w/a.txt', 'content': 42}),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

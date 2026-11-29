// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Workspace and file tools for AlteriOne `task` mode.
///
/// Provides the working directory, file operations, and shell access for runs
/// that execute goals to completion (docs/spec/task-mode.md, section 29.1).
///
/// Every file-system operation goes through the host-call surface
/// (`ExtensionContext.host`, ADR-0030): the extension never touches `dart:io`
/// and never assumes it shares a process with the core. The same
/// [WorkspaceExtension.register] runs built-in (the build entry point calls it
/// directly) and loaded (the AOT entry point calls it through `runExtension`)
/// (docs/spec/extensions.md, section 11.6).
///
/// Path safety lives in the core, never here: the host normalizes and
/// symlink-resolves every path against the run's `fsRoots` and rejects escapes
/// (docs/spec/task-mode.md, section 29.1). This extension only declares the
/// tools, their risks, and the JSON mapping.
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_sdk/alteri_one_sdk.dart';

/// The `workspace__list` tool's specification.
final ToolSpec listSpec = ToolSpec.defaults(
  name: 'list',
  llmName: 'workspace__list',
  description: 'Lists the files and directories under a workspace path.',
  risk: Risk.read,
  inputSchema: _pathSchema,
);

/// The `workspace__read` tool's specification.
final ToolSpec readSpec = ToolSpec.defaults(
  name: 'read',
  llmName: 'workspace__read',
  description:
      'Reads a UTF-8 text file from the workspace. The result is untrusted.',
  risk: Risk.read,
  inputSchema: _pathSchema,
);

/// The `workspace__search` tool's specification.
final ToolSpec searchSpec = ToolSpec.defaults(
  name: 'search',
  llmName: 'workspace__search',
  description:
      'Searches the files under a workspace path for a text query. '
      'The result is untrusted.',
  risk: Risk.read,
  inputSchema: const {
    'type': 'object',
    'properties': {
      'path': {'type': 'string'},
      'query': {'type': 'string'},
    },
    'required': ['path', 'query'],
  },
);

/// The `workspace__patch` tool's specification.
final ToolSpec patchSpec = ToolSpec.defaults(
  name: 'patch',
  llmName: 'workspace__patch',
  description:
      'Replaces a fragment in a file: `old` -> `new`, requiring exactly one '
      'occurrence. With zero or several matches the edit is rejected and the '
      'match count is returned.',
  risk: Risk.write,
  inputSchema: const {
    'type': 'object',
    'properties': {
      'path': {'type': 'string'},
      'old': {'type': 'string'},
      'new': {'type': 'string'},
    },
    'required': ['path', 'old', 'new'],
  },
);

/// The `workspace__write` tool's specification.
final ToolSpec writeSpec = ToolSpec.defaults(
  name: 'write',
  llmName: 'workspace__write',
  description:
      'Writes a whole UTF-8 text file to the workspace, overwriting it.',
  risk: Risk.write,
  inputSchema: const {
    'type': 'object',
    'properties': {
      'path': {'type': 'string'},
      'content': {'type': 'string'},
    },
    'required': ['path', 'content'],
  },
);

/// The `workspace__create` tool's specification.
final ToolSpec createSpec = ToolSpec.defaults(
  name: 'create',
  llmName: 'workspace__create',
  description:
      'Creates a new UTF-8 text file in the workspace; never overwrites an '
      'existing file.',
  risk: Risk.write,
  inputSchema: const {
    'type': 'object',
    'properties': {
      'path': {'type': 'string'},
      'content': {'type': 'string'},
    },
    'required': ['path', 'content'],
  },
);

/// The `workspace__delete` tool's specification.
final ToolSpec deleteSpec = ToolSpec.defaults(
  name: 'delete',
  llmName: 'workspace__delete',
  description: 'Deletes a file in the workspace.',
  risk: Risk.destructive,
  inputSchema: _pathSchema,
);

/// The `workspace__shell` tool's specification.
final ToolSpec shellSpec = ToolSpec.defaults(
  name: 'shell',
  llmName: 'workspace__shell',
  description:
      'Runs a command in the workspace without a shell. The command is passed '
      'as argv; shell metacharacters are rejected host-side.',
  risk: Risk.destructive,
  inputSchema: const {
    'type': 'object',
    'properties': {
      'argv': {
        'type': 'array',
        'items': {'type': 'string'},
      },
    },
    'required': ['argv'],
  },
);

const Map<String, Object?> _pathSchema = {
  'type': 'object',
  'properties': {
    'path': {'type': 'string'},
  },
  'required': ['path'],
};

/// The `workspace` extension: file, search, patch, and shell tools backed by
/// the host-call surface.
///
/// The same [register] runs built-in and loaded; all file-system access goes
/// through [ExtensionContext.host] so the extension never imports `dart:io`
/// and never assumes it shares a process with the core.
final class WorkspaceExtension implements AlteriOneExtension {
  /// Creates the extension.
  const new();

  @override
  void register(ExtensionContext ctx) {
    ctx.tool(listSpec, (input) => _list(input, ctx));
    ctx.tool(readSpec, (input) => _read(input, ctx));
    ctx.tool(searchSpec, (input) => _search(input, ctx));
    ctx.tool(patchSpec, (input) => _patch(input, ctx));
    ctx.tool(writeSpec, (input) => _write(input, ctx));
    ctx.tool(createSpec, (input) => _create(input, ctx));
    ctx.tool(deleteSpec, (input) => _delete(input, ctx));
    ctx.tool(shellSpec, (input) => _shell(input, ctx));
  }

  Future<Object?> _list(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final entries = await ctx.host.list(_path(input));
    return {'path': _path(input), 'entries': entries};
  }

  Future<Object?> _read(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final path = _path(input);
    final content = await ctx.host.read(path);
    return {'path': path, 'content': content};
  }

  Future<Object?> _search(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final path = _path(input);
    final query = _string(input, 'query');
    final matches = await ctx.host.search(path, query);
    return {'path': path, 'query': query, 'matches': matches};
  }

  Future<Object?> _patch(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final path = _path(input);
    final old = _string(input, 'old');
    final Object? newRaw = input['new'];
    if (newRaw is! String) {
      throw const FormatException('patch requires a string new');
    }
    final content = await ctx.host.read(path);
    final count = _countOccurrences(content, old);
    if (count != 1) {
      return {'path': path, 'patched': false, 'matchCount': count};
    }
    final updated = content.replaceFirst(old, newRaw);
    await ctx.host.write(path, updated);
    return {'path': path, 'patched': true, 'matchCount': count};
  }

  Future<Object?> _write(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final path = _path(input);
    final content = _string(input, 'content');
    await ctx.host.write(path, content);
    return {'path': path, 'written': true};
  }

  Future<Object?> _create(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final path = _path(input);
    final content = _string(input, 'content');
    await ctx.host.create(path, content);
    return {'path': path, 'created': true};
  }

  Future<Object?> _delete(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final path = _path(input);
    await ctx.host.delete(path);
    return {'path': path, 'deleted': true};
  }

  Future<Object?> _shell(
    Map<String, Object?> input,
    ExtensionContext ctx,
  ) async {
    final Object? argvRaw = input['argv'];
    if (argvRaw is! List) {
      throw const FormatException('shell requires an argv list');
    }
    final argv = argvRaw.cast<String>();
    final result = await ctx.host.shell(argv);
    return result;
  }

  static String _path(Map<String, Object?> input) => _string(input, 'path');

  static String _string(Map<String, Object?> input, String key) {
    final Object? value = input[key];
    if (value is! String) {
      throw FormatException('workspace tool requires a string $key');
    }
    return value;
  }

  static int _countOccurrences(String haystack, String needle) {
    if (needle.isEmpty) return 0;
    var count = 0;
    var index = haystack.indexOf(needle);
    while (index != -1) {
      count++;
      index = haystack.indexOf(needle, index + needle.length);
    }
    return count;
  }
}

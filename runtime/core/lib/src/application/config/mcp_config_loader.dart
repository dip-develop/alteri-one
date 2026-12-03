// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Loads and validates the `mcp` configuration block
/// (docs/spec/integrations-lsp-mcp.md, section 28.3).
///
/// The loader is file-free: it takes the already-merged `mcp` block (a plain
/// `Map<String, Object?>`) and returns the parsed [McpServerSpec] list. It runs
/// the section 14.3 pipeline: validate the shape against the schemantic schema
/// (which rejects an unknown key through `additionalProperties: false`), then
/// the semantic checks of step 5 — `env_allow` names must be backed by a
/// `host.secret:<NAME>` permission, a `tools.overrides` risk may only raise the
/// risk (never lower it below `tools.default_risk`), and the transport must be
/// `stdio` (with a `command`) or `http` (with a `url`). A malformed block
/// raises [ConfigurationException].
///
/// No `${env:...}` substitution happens here (section 14.3 step 2 is the
/// profile's concern); `env_allow` names are preserved literally so the host
/// resolves them from the secret store at spawn time (ADR-0033).
library;

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

import '../../config/mcp_schema.dart';
import 'configuration_exception.dart';

/// One validated MCP server entry of the `mcp.servers` block (section 28.3).
///
/// A pure value: the loader copies the lists and the override map into
/// unmodifiable views, so a caller cannot change a spec by mutating what it
/// passed in. The core never imports `extensions/mcp` (AGENTS.md invariant 1);
/// this type is the serializable hand-off the host delivers to the extension.
final class McpServerSpec {
  /// Creates the spec.
  ///
  /// Copies [command], [args], [permissions], and [envAllow] into unmodifiable
  /// lists and [overrides] into an unmodifiable map.
  new({
    required this.id,
    required this.transport,
    required List<String> command,
    required List<String> args,
    this.url,
    required List<String> permissions,
    required List<String> envAllow,
    this.maxOutputBytes,
    this.defaultRisk,
    required Map<String, Risk> overrides,
  }) : command = List.unmodifiable(command),
       args = List.unmodifiable(args),
       permissions = List.unmodifiable(permissions),
       envAllow = List.unmodifiable(envAllow),
       overrides = Map.unmodifiable(overrides);

  /// The server id, the key under `mcp.servers`, for example `issues`.
  final String id;

  /// The transport: `stdio` or `http` (streamable HTTP).
  final String transport;

  /// The executable and its arguments as a single argv list for `stdio`.
  final List<String> command;

  /// Additional arguments appended to [command] for `stdio`.
  final List<String> args;

  /// The endpoint for the streamable HTTP transport.
  final String? url;

  /// The permissions the server needs, for example `process:example-mcp-server`.
  final List<String> permissions;

  /// The environment variables the server process may read, preserved
  /// literally (no `${env:...}` substitution at parse time).
  final List<String> envAllow;

  /// The maximum size in bytes of a text result block before truncation.
  final int? maxOutputBytes;

  /// The risk applied to a tool without an override, or `null` when unset.
  final Risk? defaultRisk;

  /// Per-tool risk overrides, keyed by the server-side tool name. Each value is
  /// greater than or equal to [defaultRisk] (an override never lowers the risk).
  final Map<String, Risk> overrides;
}

/// Loads a list of [McpServerSpec] from the `mcp` block (section 28.3).
final class McpConfigLoader {
  /// Creates the loader.
  const new();

  /// Parses [mcpBlock] (the value under the `mcp` key of `alterione.yaml`) into
  /// one [McpServerSpec] per configured server.
  ///
  /// Throws [ConfigurationException] when the block fails schema validation (a
  /// wrong type, a missing required field, or an unknown key), names a transport
  /// other than `stdio` or `http`, omits the `command` a `stdio` server needs or
  /// the `url` an `http` server needs, lists an `env_allow` name without a
  /// matching `host.secret:<NAME>` permission, or sets a `tools.overrides` risk
  /// that is not a [Risk] or that lowers [McpServerSpec.defaultRisk].
  Future<List<McpServerSpec>> load(Map<String, Object?> mcpBlock) async {
    final Map<String, Object?> json = _deepPlain(mcpBlock);

    final errors = await McpConfig.$schema.validate(json);
    if (errors.isNotEmpty) {
      throw ConfigurationException(
        'invalid mcp block: '
        '${errors.map((error) => error.toErrorString()).join('; ')}',
      );
    }

    final McpConfig config = McpConfig.fromJson(json);
    final specs = <McpServerSpec>[];
    for (final MapEntry(key: id, value: server) in config.servers.entries) {
      specs.add(_map(id, server));
    }
    return specs;
  }

  McpServerSpec _map(String id, McpServerConfig server) {
    final transport = server.transport;
    final command = server.command ?? const <String>[];
    final url = server.url;
    switch (transport) {
      case 'stdio':
        if (command.isEmpty) {
          throw ConfigurationException(
            'mcp server "$id" uses the stdio transport but has no "command"',
          );
        }
      case 'http':
        if (url == null || url.isEmpty) {
          throw ConfigurationException(
            'mcp server "$id" uses the http transport but has no "url"',
          );
        }
      default:
        throw ConfigurationException(
          'mcp server "$id" has unknown transport "$transport"; '
          'expected "stdio" or "http"',
        );
    }

    final permissions = server.permissions ?? const <String>[];
    final envAllow = server.envAllow ?? const <String>[];
    final secretGrants = <String>{
      for (final permission in permissions)
        if (permission.startsWith('host.secret:'))
          permission.substring('host.secret:'.length),
    };
    for (final name in envAllow) {
      if (!secretGrants.contains(name)) {
        throw ConfigurationException(
          'mcp server "$id" lists env_allow "$name" with no matching '
          '"host.secret:$name" permission',
        );
      }
    }

    final tools = server.tools;
    final defaultRisk = _riskOrNull(tools?.defaultRisk);
    final overrides = _mapOverrides(id, tools?.overrides, defaultRisk);

    return McpServerSpec(
      id: id,
      transport: transport,
      command: command,
      args: server.args ?? const <String>[],
      url: url,
      permissions: permissions,
      envAllow: envAllow,
      maxOutputBytes: server.maxOutputBytes,
      defaultRisk: defaultRisk,
      overrides: overrides,
    );
  }

  Map<String, Risk> _mapOverrides(
    String id,
    Map<String, String>? overrides,
    Risk? defaultRisk,
  ) {
    if (overrides == null) return const <String, Risk>{};
    // The implicit baseline when `default_risk` is unset is `external`, the
    // same value the extension applies at spawn; validating against it here
    // keeps core and the extension in agreement (an override may never lower
    // the risk below the baseline, set or implicit).
    final baseline = defaultRisk ?? Risk.external;
    final result = <String, Risk>{};
    for (final MapEntry(key: tool, value: token) in overrides.entries) {
      final risk = _risk(token, context: 'for tool "$tool"');
      if (risk.index < baseline.index) {
        throw ConfigurationException(
          'mcp server "$id" sets risk ${risk.name} for tool "$tool", '
          'lower than default_risk ${baseline.name}',
        );
      }
      result[tool] = risk;
    }
    return result;
  }

  Risk? _riskOrNull(String? token) {
    if (token == null) return null;
    return _risk(token);
  }

  Risk _risk(String token, {String context = ''}) {
    for (final risk in Risk.values) {
      if (risk.name == token) return risk;
    }
    return throw ConfigurationException(
      'unknown risk "$token"${context.isEmpty ? '' : ' $context'}',
    );
  }

  Map<String, Object?> _deepPlain(Map<Object?, Object?> document) => {
    for (final MapEntry(:key, :value) in document.entries)
      key.toString(): _deepValue(value),
  };

  Object? _deepValue(Object? value) {
    if (value is Map) {
      return _deepPlain(value);
    }
    if (value is List) {
      return [for (final Object? item in value) _deepValue(item)];
    }
    return value;
  }
}

/// Serializes [specs] into the `mcp` configuration block JSON map
/// (`{'servers': {id: {...}}}`) the daemon injects into the built-in context
/// and the loaded-extension transport (M8 Step 4; Option B).
///
/// The result is a plain JSON map derived from the core-owned [McpServerSpec]
/// list; the core never imports `extensions/mcp` (AGENTS.md invariant 1), so
/// this is the serializable hand-off the daemon delivers as the `mcp` block
/// (`ExtensionContext.config('mcp')`). The shape mirrors the `mcp` block schema
/// (`mcp_schema.dart`): `transport`, `command`, `args`, `url`, `permissions`,
/// `env_allow`, `max_output_bytes`, and `tools.{default_risk,overrides}`.
Map<String, Object?> mcpBlockFromSpecs(List<McpServerSpec> specs) => {
  'servers': {
    for (final McpServerSpec spec in specs) spec.id: _serverJson(spec),
  },
};

Map<String, Object?> _serverJson(McpServerSpec spec) => {
  'transport': spec.transport,
  'command': spec.command,
  'args': spec.args,
  'url': ?spec.url,
  'permissions': spec.permissions,
  'env_allow': spec.envAllow,
  'max_output_bytes': ?spec.maxOutputBytes,
  'tools': {
    'default_risk': ?spec.defaultRisk?.name,
    'overrides': {
      for (final MapEntry(key: tool, value: risk) in spec.overrides.entries)
        tool: risk.name,
    },
  },
};

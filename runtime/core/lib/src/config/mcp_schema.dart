// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:schemantic/schemantic.dart';

part 'mcp_schema.g.dart';

/// The JSON Schema of the `mcp` configuration block
/// (docs/spec/integrations-lsp-mcp.md, section 28.3).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The risk
/// tokens in [McpToolsConfig] stay plain strings; the daemon config validates
/// them semantically against `Risk`, the same split the profile loader uses.
@Schema(additionalProperties: false)
abstract class $McpConfig {
  /// The MCP servers, keyed by server id, for example `issues`.
  Map<String, $McpServerConfig> get servers;
}

/// One MCP server entry of the `mcp.servers` block (section 28.3).
@Schema(additionalProperties: false)
abstract class $McpServerConfig {
  /// The transport: `stdio` or `http` (streamable HTTP).
  String get transport;

  /// The executable and its arguments as a single argv list for the `stdio`
  /// transport, for example `[example-mcp-server, --stdio]`.
  List<String>? get command;

  /// Additional arguments appended to [command] for the `stdio` transport.
  List<String>? get args;

  /// The endpoint for the streamable HTTP transport.
  String? get url;

  /// The permissions the server needs, for example `process:example-mcp-server`.
  List<String>? get permissions;

  /// The environment variables the server process may read.
  @Field(name: 'env_allow')
  List<String>? get envAllow;

  /// The maximum size in bytes of a text result block before truncation.
  @Field(name: 'max_output_bytes')
  int? get maxOutputBytes;

  /// The per-tool risk configuration.
  $McpToolsConfig? get tools;
}

/// The `tools` block of an MCP server (section 28.3).
@Schema(additionalProperties: false)
abstract class $McpToolsConfig {
  /// The risk applied to a tool without an override, for example `external`.
  @Field(name: 'default_risk')
  String? get defaultRisk;

  /// Per-tool risk overrides, keyed by the server-side tool name.
  Map<String, String>? get overrides;
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0.

import 'package:alteri_one_contracts/alteri_one_contracts.dart';

/// How the extension reaches an MCP server (docs/spec/integrations-lsp-mcp.md
/// §28.3).
enum McpTransportKind {
  /// A child process spoken to over newline-delimited JSON-RPC 2.0 on
  /// stdin/stdout.
  stdio,

  /// A Streamable HTTP endpoint.
  http,
}

/// Per-server configuration for `alteri_one_ext_mcp`
/// (docs/spec/integrations-lsp-mcp.md §28.3).
///
/// The owner sets this in the `mcp.servers` block; the model can neither choose
/// a server nor change its command, address, or environment. The extension
/// receives an immutable list of these at construction (built-in mode) or
/// through the host configuration channel (loaded mode, M8 Step 4).
///
/// A stdio server sets [transport] to [McpTransportKind.stdio] with [command]
/// (and optional [args], [envAllow]); an HTTP server sets it to
/// [McpTransportKind.http] with [url].
final class McpServerConfig {
  /// Creates a server configuration.
  const new({
    required this.id,
    this.transport = McpTransportKind.stdio,
    this.command = const [],
    this.args = const [],
    this.url,
    this.envAllow = const [],
    this.maxOutputBytes = ToolSpec.defaultMaxOutputBytes,
    this.permissions = const [],
    this.defaultRisk = Risk.external,
    this.overrides = const {},
    this.protocolVersion,
  });

  /// The server identifier, used in the tool name `mcp__{server}_{tool}`.
  final String id;

  /// The transport kind.
  final McpTransportKind transport;

  /// The command and arguments for a stdio server (empty for HTTP).
  final List<String> command;
  final List<String> args;

  /// The Streamable HTTP endpoint URL (null for stdio).
  final String? url;

  /// The only environment variable names a stdio child receives; each value is
  /// resolved host-side from `${env:...}` and gated by `host.secret:<NAME>`
  /// (docs/spec/integrations-lsp-mcp.md §28.1, ADR-0033).
  final List<String> envAllow;

  /// The maximum number of bytes a text block of a tool result contributes to
  /// the model context; longer text is truncated (section 28.3). Defaults to
  /// [ToolSpec.defaultMaxOutputBytes] when the configuration omits it.
  final int maxOutputBytes;

  /// Granted permissions, for example `process:example` or
  /// `net:api.example.net`. The host enforces them on every host-call.
  final List<String> permissions;

  /// The risk applied to every tool of this server unless overridden.
  final Risk defaultRisk;

  /// Per-tool risk overrides, keyed by the server-side tool name. An override
  /// may raise a risk, never lower it below [defaultRisk]
  /// (docs/spec/integrations-lsp-mcp.md §28.3).
  final Map<String, Risk> overrides;

  /// The preferred MCP protocol version, or `null` for the SDK default
  /// (2026-07-28 with legacy fallback). A server that does not support an
  /// agreed version is rejected at connect (docs/spec/integrations-lsp-mcp.md
  /// §28.3).
  final String? protocolVersion;
}

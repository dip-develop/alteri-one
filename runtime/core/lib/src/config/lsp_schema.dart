// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:schemantic/schemantic.dart';

part 'lsp_schema.g.dart';

/// The JSON Schema of the `lsp` configuration block
/// (docs/spec/integrations-lsp-mcp.md, section 28.2).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// `start` and `idle_shutdown` tokens stay plain strings; the daemon config
/// validates them semantically, the same split the profile loader uses.
@Schema(additionalProperties: false)
abstract class $LspConfig {
  /// The language servers, keyed by server id, for example `dart`.
  Map<String, $LspServerConfig> get servers;
}

/// One language server entry of the `lsp.servers` block (section 28.2).
@Schema(additionalProperties: false)
abstract class $LspServerConfig {
  /// The command and arguments that start the server as a single argv list, for
  /// example `[dart, language-server]`. Required: the model must never supply
  /// the command.
  List<String> get command;

  /// The language identifiers this server handles, for example `[dart]`.
  List<String>? get languages;

  /// Files that mark a directory as a project root, for example
  /// `[pubspec.yaml]`.
  @Field(name: 'root_markers')
  List<String>? get rootMarkers;

  /// The permissions the server needs, for example `process:dart`.
  List<String>? get permissions;

  /// The environment variables the server process may read.
  @Field(name: 'env_allow')
  List<String>? get envAllow;

  /// How the server starts, for example `on_demand`.
  String? get start;

  /// How long the server stays idle before it is shut down, for example `10m`.
  @Field(name: 'idle_shutdown')
  String? get idleShutdown;
}

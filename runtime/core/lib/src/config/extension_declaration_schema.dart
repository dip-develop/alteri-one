// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:schemantic/schemantic.dart';

part 'extension_declaration_schema.g.dart';

/// The JSON Schema of an extension declaration `extension.yaml`
/// (docs/spec/extensions.md, section 11.7).
///
/// The declaration is the static half of an extension's identity: the build and
/// the runtime both read it, so it is validated with the same pipeline as a
/// `distribution.yaml`. `additionalProperties: false` on every object rejects
/// an unknown key. The build records the runtime-provided contents separately;
/// the declaration carries no `observes`.
@Schema(additionalProperties: false)
abstract class $ExtensionDeclaration {
  /// The extension id, for example `weather`.
  String get id;

  /// The class name the build and runtime call, for example
  /// `WeatherExtension`.
  String get entry;

  /// The permission strings the extension asks the owner to approve. Empty
  /// when the extension calls no host API.
  List<String> get permissions;

  /// What the extension statically registers. Optional: the recording harness
  /// is otherwise the only source.
  $ExtensionDeclarationProvides? get provides;
}

/// The static contents an extension registers (section 11.7).
@Schema(additionalProperties: false)
abstract class $ExtensionDeclarationProvides {
  /// Tool names without the `{extId}__` prefix.
  List<String>? get tools;

  /// Trigger ids the extension registers.
  List<String>? get triggers;

  /// Channel ids the extension registers.
  List<String>? get channels;

  /// Context provider ids the extension registers.
  List<String>? get context;

  /// Whether the extension is a memory backend.
  @Field(name: 'memory_backend')
  bool? get memoryBackend;

  /// Skill names the extension ships.
  List<String>? get skills;
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:schemantic/schemantic.dart';

import 'manifest.dart';

part 'frames.g.dart';

/// The `kind` discriminator value of a [HelloFrame].
const String helloFrameKind = 'hello';

/// The `kind` discriminator value of a [CallFrame].
const String callFrameKind = 'call';

/// The `kind` discriminator value of a [CallResultFrame].
const String callResultFrameKind = 'call.result';

/// The `kind` discriminator value of a [CallErrorFrame].
const String callErrorFrameKind = 'call.error';

/// The `kind` discriminator value of a [CancelFrame].
const String cancelFrameKind = 'cancel';

/// The `kind` discriminator value of an [EventFrame].
const String eventFrameKind = 'event';

/// The `kind` discriminator value of a [HostRequestFrame].
const String hostRequestFrameKind = 'host.request';

/// The `kind` discriminator value of a [HostResultFrame].
const String hostResultFrameKind = 'host.result';

/// The `kind` discriminator value of a [HostErrorFrame].
const String hostErrorFrameKind = 'host.error';

/// The `kind` discriminator value of a [ConfigFrame].
const String configFrameKind = 'config';

/// The extension-to-host greeting (docs/spec/extensions.md, section 11.2).
///
/// Carries the extension `manifest`, the feature `provides` tokens, and the
/// `protocolVersion` the extension speaks. The extension's reply [SendPort] is
/// not JSON-serializable, so it is passed natively over the isolate port
/// alongside this frame, never inside it (ADR-0022).
@Schema()
abstract class $HelloFrame {
  /// The frame discriminator, always [helloFrameKind].
  @Field(name: 'kind', defaultValue: helloFrameKind)
  String get kind;

  /// The protocol version the extension speaks.
  @IntegerField(name: 'protocol_version', defaultValue: 1)
  int? get protocolVersion;

  /// The extension manifest (identity, contents, permissions, signature).
  @Field(name: 'manifest')
  $ExtensionManifest get manifest;

  /// Feature tokens the extension provides, for example `tools` or `memory`.
  @Field(name: 'provides')
  List<String> get provides;
}

/// A host-to-extension tool call (docs/spec/extensions.md, section 11.5).
@Schema()
abstract class $CallFrame {
  /// The frame discriminator, always [callFrameKind].
  @Field(name: 'kind', defaultValue: callFrameKind)
  String get kind;

  /// The call correlation id.
  @Field(name: 'id')
  String get id;

  /// The canonical tool name to run.
  @Field(name: 'tool')
  String get tool;

  /// The tool input as a raw JSON object (no fixed schema).
  @Field(name: 'input', defaultValue: {})
  Map<String, Object?>? get input;
}

/// An extension-to-host successful call result.
@Schema()
abstract class $CallResultFrame {
  /// The frame discriminator, always [callResultFrameKind].
  @Field(name: 'kind', defaultValue: callResultFrameKind)
  String get kind;

  /// The call correlation id.
  @Field(name: 'id')
  String get id;

  /// The tool output as a raw JSON value.
  @Field(name: 'output')
  Object? get output;
}

/// An extension-to-host failed call.
@Schema()
abstract class $CallErrorFrame {
  /// The frame discriminator, always [callErrorFrameKind].
  @Field(name: 'kind', defaultValue: callErrorFrameKind)
  String get kind;

  /// The call correlation id.
  @Field(name: 'id')
  String get id;

  /// The error code, for example `tool_unavailable`.
  @Field(name: 'code')
  String get code;

  /// The human-readable message (never a secret).
  @Field(name: 'message')
  String get message;
}

/// A host-to-extension request to drop an in-flight call.
@Schema()
abstract class $CancelFrame {
  /// The frame discriminator, always [cancelFrameKind].
  @Field(name: 'kind', defaultValue: cancelFrameKind)
  String get kind;

  /// The call correlation id to cancel.
  @Field(name: 'id')
  String get id;
}

/// A host-to-extension observation frame wrapping one [AgentEvent]
/// (docs/spec/extensions.md, section 11.3).
///
/// [AgentEvent] is a hand-written sealed hierarchy with its own `type`
/// discriminator and `toJson`/`fromJson` (schemantic does not describe sealed
/// hierarchies), so the event is carried as a raw JSON object and encoded and
/// decoded through `AgentEvent` itself.
@Schema()
abstract class $EventFrame {
  /// The frame discriminator, always [eventFrameKind].
  @Field(name: 'kind', defaultValue: eventFrameKind)
  String get kind;

  /// The serialized [AgentEvent] (`AgentEvent.toJson()` output).
  @Field(name: 'event')
  Map<String, Object?> get event;
}

/// An extension-to-host host-call request (docs/spec/extensions.md, section
/// 11.7; ADR-0030).
///
/// The extension asks the host to run one host operation named [op] with
/// [args]; the host replies with a [HostResultFrame] or a [HostErrorFrame]
/// carrying the same [id]. The op names are the [HostClient] methods
/// (`read`/`write`/`create`/`delete`/`list`/`search`/`shell`/`secret`/
/// `netGet`/`memoryStore`/`memoryRecall`); an unknown op is answered
/// `invalid_request`.
@Schema()
abstract class $HostRequestFrame {
  /// The frame discriminator, always [hostRequestFrameKind].
  @Field(name: 'kind', defaultValue: hostRequestFrameKind)
  String get kind;

  /// The request correlation id, echoed on the reply frame.
  @Field(name: 'id')
  String get id;

  /// The host operation to run, for example `read` or `shell`.
  @Field(name: 'op')
  String get op;

  /// The operation arguments as a raw JSON object (no fixed schema).
  @Field(name: 'args', defaultValue: {})
  Map<String, Object?>? get args;
}

/// A host-to-extension successful host-call result.
@Schema()
abstract class $HostResultFrame {
  /// The frame discriminator, always [hostResultFrameKind].
  @Field(name: 'kind', defaultValue: hostResultFrameKind)
  String get kind;

  /// The request correlation id.
  @Field(name: 'id')
  String get id;

  /// The operation result as a raw JSON value.
  @Field(name: 'result')
  Object? get result;
}

/// A host-to-extension failed host-call.
@Schema()
abstract class $HostErrorFrame {
  /// The frame discriminator, always [hostErrorFrameKind].
  @Field(name: 'kind', defaultValue: hostErrorFrameKind)
  String get kind;

  /// The request correlation id.
  @Field(name: 'id')
  String get id;

  /// The error code, for example `forbidden` or `invalid_path`.
  @Field(name: 'code')
  String get code;

  /// The human-readable message (never a secret).
  @Field(name: 'message')
  String get message;
}

/// A host-to-extension configuration delivery (M8 Step 4; Option B).
///
/// The daemon injects the built-in configuration, and the host sends one
/// [ConfigFrame] per configuration block after the `hello` handshake, so a
/// loaded extension can read its own block through
/// `ExtensionContext.config(block)` before it registers. [block] names the
/// configuration block (for example `mcp`); [config] is the validated JSON map
/// for that block. An unknown block is ignored by an older extension, and an
/// older host that sends no frame leaves `config(block)` returning `null`
/// (additive, backward compatible).
@Schema()
abstract class $ConfigFrame {
  /// The frame discriminator, always [configFrameKind].
  @Field(name: 'kind', defaultValue: configFrameKind)
  String get kind;

  /// The configuration block name, for example `mcp`.
  @Field(name: 'block')
  String get block;

  /// The validated JSON map for the block (no fixed schema).
  @Field(name: 'config', defaultValue: {})
  Map<String, Object?>? get config;
}

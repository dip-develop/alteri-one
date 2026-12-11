// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// A message in the chat transcript as the shell renders it, mapped from the
/// REST transcript in the data layer so presentation code never imports
/// `alteri_one_client`.
final class ChatMessage {
  /// Creates a chat message.
  const new({
    required this.role,
    required this.text,
    this.seq,
    this.at,
    this.toolCalls = const <ChatToolCall>[],
    this.toolResults = const <ChatToolResult>[],
    this.taints,
  });

  /// Who wrote the message.
  final ChatRole role;

  /// The message text; empty for a pure tool message.
  final String text;

  /// The entry's position in the run, or `null` for a message the pane holds
  /// itself (the owner's prompt and the reply fallback).
  final int? seq;

  /// When the daemon recorded the message, when known.
  final DateTime? at;

  /// The tool calls attached to an assistant message.
  final List<ChatToolCall> toolCalls;

  /// The tool results attached to a tool message.
  final List<ChatToolResult> toolResults;

  /// The untrusted-source labels active when the entry was recorded, or `null`
  /// when the message did not come from the transcript.
  final List<String>? taints;
}

/// The role of a transcript entry.
enum ChatRole {
  /// A system prompt.
  system,

  /// The owner's message.
  user,

  /// The model's reply.
  assistant,

  /// A tool result.
  tool,
}

/// A tool call in a chat message.
final class ChatToolCall {
  /// Creates a tool call.
  const new({
    required this.id,
    required this.name,
    this.input,
    this.malformed = false,
    this.reason,
  });

  /// The call identifier the matching result refers to.
  final String id;

  /// The tool name.
  final String name;

  /// The decoded JSON arguments, or `null` when none were sent.
  final Object? input;

  /// Whether the arguments failed to parse.
  final bool malformed;

  /// Why the arguments are malformed, when [malformed] is `true`.
  final String? reason;
}

/// A tool result in a chat message.
final class ChatToolResult {
  /// Creates a tool result.
  const new({required this.callId, this.value, this.error});

  /// The tool call this result answers.
  final String callId;

  /// The decoded JSON result, or `null` when the call failed.
  final Object? value;

  /// The error code when the call failed, else `null`.
  final String? error;
}

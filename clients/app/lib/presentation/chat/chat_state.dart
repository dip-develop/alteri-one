// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import '../../domain/chat_message.dart';

/// The state the chat pane renders.
final class ChatState {
  const new({
    this.messages = const <ChatMessage>[],
    this.sending = false,
    this.loadingTranscript = false,
    this.followedRunId,
    this.error,
    this.unauthorized = false,
  });

  /// The conversation so far, oldest message first.
  final List<ChatMessage> messages;

  /// Whether a chat run is being created; Send is disabled while true.
  final bool sending;

  /// Whether the transcript snapshot is being loaded.
  final bool loadingTranscript;

  /// The chat run the pane follows for its reply, or `null` before the first
  /// submit and while a submit is in flight.
  final String? followedRunId;

  /// A submit or transcript failure, cleared on the next successful request.
  final String? error;

  /// Whether the failure was a rejected token, so the pane can show an
  /// unauthorized-style hint instead of a generic error.
  final bool unauthorized;

  /// Returns a copy with the given fields replaced.
  ChatState copyWith({
    List<ChatMessage>? messages,
    bool? sending,
    bool? loadingTranscript,
    Object? followedRunId = _unset,
    Object? error = _unset,
    bool? unauthorized,
  }) => ChatState(
    messages: messages ?? this.messages,
    sending: sending ?? this.sending,
    loadingTranscript: loadingTranscript ?? this.loadingTranscript,
    followedRunId: identical(followedRunId, _unset)
        ? this.followedRunId
        : followedRunId as String?,
    error: identical(error, _unset) ? this.error : error as String?,
    unauthorized: unauthorized ?? this.unauthorized,
  );

  static const Object _unset = Object();
}

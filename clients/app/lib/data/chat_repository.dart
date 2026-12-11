// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_client/alteri_one_client.dart';
import 'package:injectable/injectable.dart';

import '../domain/chat_error.dart';
import '../domain/chat_message.dart';

/// The chat operations the shell needs, expressed in [ChatMessage] and
/// [ChatError] so presentation code never imports `alteri_one_client`.
abstract interface class ChatRepository {
  /// Starts a chat run with [profile] and [input] and returns the run id.
  Future<String> createRun({required String profile, required String input});

  /// Returns the transcript of run [runId], oldest entry first.
  Future<List<ChatMessage>> getTranscript(String runId);
}

/// A [ChatRepository] over the REST client.
@LazySingleton(as: ChatRepository)
final class ApiChatRepository implements ChatRepository {
  new(this._client);

  final AlteriOneClient _client;

  @override
  Future<String> createRun({required String profile, required String input}) =>
      _guard(
        () => _client.createRun(profile: profile, input: input, mode: 'chat'),
      );

  @override
  Future<List<ChatMessage>> getTranscript(String runId) => _guard(
    () async =>
        (await _client.getTranscript(runId)).entries.map(_mapEntry).toList(),
  );

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on ApiException catch (error) {
      throw _translate(error);
    } on Object {
      throw const ChatFailure('the daemon is unreachable');
    }
  }

  static ChatError _translate(ApiException error) => switch (error.statusCode) {
    401 || 403 => const ChatUnauthorizedError(),
    >= 500 => const ChatFailure('the daemon could not complete the request'),
    _ => ChatFailure(error.message),
  };

  static ChatMessage _mapEntry(TranscriptEntryView entry) => ChatMessage(
    role: _role(entry.role),
    text: entry.text,
    seq: entry.seq,
    at: entry.at,
    toolCalls: entry.toolCalls.map(_mapCall).toList(),
    toolResults: entry.toolResults.map(_mapResult).toList(),
    taints: entry.taints,
  );

  static ChatToolCall _mapCall(ToolCallView view) => ChatToolCall(
    id: view.id,
    name: view.name,
    input: view.input,
    malformed: view.malformed,
    reason: view.reason,
  );

  static ChatToolResult _mapResult(ToolResultView view) =>
      ChatToolResult(callId: view.callId, value: view.value, error: view.error);

  static ChatRole _role(String name) => switch (name) {
    'user' => ChatRole.user,
    'assistant' => ChatRole.assistant,
    'tool' => ChatRole.tool,
    _ => ChatRole.system,
  };
}

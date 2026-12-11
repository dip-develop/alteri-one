// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';

import '../../data/app_event_bus.dart';
import '../../data/chat_repository.dart';
import '../../domain/app_event.dart';
import '../../domain/chat_error.dart';
import '../../domain/chat_message.dart';
import '../../domain/run_state.dart';
import 'chat_state.dart';

/// Inputs the chat pane sends to [ChatBloc].
sealed class ChatEvent {
  const new();
}

/// Starts a chat run with [profile] and [input].
final class ChatSubmitted extends ChatEvent {
  const new({required this.profile, required this.input});

  /// The profile to run.
  final String profile;

  /// The owner's message.
  final String input;
}

/// The connection was re-established, so the followed transcript is reloaded.
final class ChatReconnected extends ChatEvent {
  const new();
}

/// An [AppEvent] arrived from the connection layer over the bus.
final class ChatAppEventReceived extends ChatEvent {
  const new(this.event);

  /// The mapped event.
  final AppEvent event;
}

/// Runs chat through `mode: chat`, follows the started run, and renders its
/// transcript (docs/spec/clients-cli.md, section 20).
///
/// The snapshot is loaded when the run is created, when it starts, and when it
/// finishes; the finish load is what brings the tool calls and the results into
/// the pane. `run.delta` is not consumed: the daemon does not publish it today.
@lazySingleton
final class ChatBloc extends Bloc<ChatEvent, ChatState> {
  /// Creates the bloc over [repository] and subscribes to [bus].
  new(this._repository, AppEventBus bus) : super(const ChatState()) {
    on<ChatSubmitted>(_onSubmit);
    on<ChatReconnected>(_onReconnected);
    on<ChatAppEventReceived>(_onAppEvent);
    _busSubscription = bus.events.listen(
      (AppEvent event) => add(ChatAppEventReceived(event)),
    );
  }

  final ChatRepository _repository;
  late final StreamSubscription<AppEvent> _busSubscription;

  /// Bumped by every [_loadTranscript] call. Handlers for different event types
  /// run concurrently, so a load can be overtaken by a newer one; only the
  /// newest may apply its snapshot, or a slow reply-less snapshot would land
  /// after the finished run and drop its reply.
  int _loadGeneration = 0;

  static const String _fallbackError = 'the daemon is unreachable';
  static const Set<String> _failedStates = <String>{
    RunState.failed,
    RunState.cancelled,
    RunState.interrupted,
    RunState.budgetExceeded,
  };

  Future<void> _onSubmit(ChatSubmitted event, Emitter<ChatState> emit) async {
    final String input = event.input.trim();
    if (input.isEmpty || state.sending) return;
    emit(
      state.copyWith(
        sending: true,
        error: null,
        unauthorized: false,
        followedRunId: null,
        // The owner's message is shown before the request, so a rejected token
        // or an unreachable daemon never discards what was typed. Each submit
        // starts a run of its own and the daemon keeps no session continuity
        // between runs, so the pane shows the new run only.
        messages: <ChatMessage>[ChatMessage(role: ChatRole.user, text: input)],
      ),
    );
    try {
      final String id = await _repository.createRun(
        profile: event.profile,
        input: input,
      );
      emit(state.copyWith(sending: false, followedRunId: id));
      // `run.started` can be published before this response arrives, in which
      // case the handler below saw no followed run yet; load the snapshot here
      // so the initial state never depends on that ordering.
      await _loadTranscript(id, emit);
    } on ChatUnauthorizedError catch (error) {
      emit(
        state.copyWith(
          sending: false,
          unauthorized: true,
          error: error.message,
        ),
      );
    } on ChatError catch (error) {
      emit(state.copyWith(sending: false, error: error.message));
    } on Object {
      emit(state.copyWith(sending: false, error: _fallbackError));
    }
  }

  Future<void> _onReconnected(
    ChatReconnected event,
    Emitter<ChatState> emit,
  ) async {
    final String? runId = state.followedRunId;
    if (runId == null) return;
    await _loadTranscript(runId, emit);
  }

  Future<void> _onAppEvent(
    ChatAppEventReceived received,
    Emitter<ChatState> emit,
  ) async {
    final AppEvent event = received.event;
    switch (event) {
      case RunStartedEvent(:final runId) when runId == state.followedRunId:
        await _loadTranscript(runId, emit);
      case RunFinishedEvent(:final runId, state: final runState, :final result)
          when runId == state.followedRunId:
        await _onFinished(runId, runState, result, emit);
      default:
        break;
    }
  }

  Future<void> _onFinished(
    String runId,
    String runState,
    String? result,
    Emitter<ChatState> emit,
  ) async {
    // The transcript is what carries the tool calls and the results of the
    // run, so the finished run is reloaded before its reply is considered. A
    // successful load clears the error; a failed run sets its error after it.
    await _loadTranscript(runId, emit);
    if (state.followedRunId != runId) return;
    if (_failedStates.contains(runState)) {
      emit(state.copyWith(error: 'run $runId ended: $runState'));
      return;
    }
    final String? reply = result;
    if (reply == null || reply.trim().isEmpty) return;
    // Transcript writes are deliberately swallowed (transcript_recorder.dart),
    // so a missing entry is normal; the final result is the fallback copy.
    if (_hasReply(state.messages, reply)) return;
    emit(
      state.copyWith(
        messages: <ChatMessage>[
          ...state.messages,
          ChatMessage(role: ChatRole.assistant, text: reply),
        ],
      ),
    );
  }

  static bool _hasReply(List<ChatMessage> messages, String reply) {
    final String text = reply.trim();
    return messages.any(
      (ChatMessage message) =>
          message.role == ChatRole.assistant && message.text.trim() == text,
    );
  }

  Future<void> _loadTranscript(String runId, Emitter<ChatState> emit) async {
    if (state.followedRunId != runId) return;
    final int generation = ++_loadGeneration;
    emit(state.copyWith(loadingTranscript: true, error: null));
    try {
      final List<ChatMessage> messages = await _repository.getTranscript(runId);
      if (_isSuperseded(generation, runId)) return;
      emit(
        state.copyWith(
          // The transcript holds the assistant turns and the tool results
          // only (runtime/core agent_loop.dart), so the owner's messages are
          // kept from this side instead of being replaced by the snapshot.
          messages: <ChatMessage>[
            ...state.messages.where(
              (ChatMessage message) => message.role == ChatRole.user,
            ),
            ...messages,
          ],
          loadingTranscript: false,
          error: null,
          unauthorized: false,
        ),
      );
    } on ChatUnauthorizedError catch (error) {
      if (_isSuperseded(generation, runId)) return;
      emit(
        state.copyWith(
          loadingTranscript: false,
          unauthorized: true,
          error: error.message,
        ),
      );
    } on ChatError catch (error) {
      if (_isSuperseded(generation, runId)) return;
      emit(state.copyWith(loadingTranscript: false, error: error.message));
    } on Object {
      if (_isSuperseded(generation, runId)) return;
      emit(state.copyWith(loadingTranscript: false, error: _fallbackError));
    }
  }

  bool _isSuperseded(int generation, String runId) =>
      generation != _loadGeneration || state.followedRunId != runId;

  @override
  Future<void> close() async {
    await _busSubscription.cancel();
    await super.close();
  }
}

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
/// The snapshot is loaded when the followed run starts and after a reconnect,
/// so a restored shell continues where it left off. `run.delta` is not
/// consumed: the daemon does not publish it today.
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
    emit(state.copyWith(sending: true, error: null, unauthorized: false));
    try {
      final String id = await _repository.createRun(
        profile: event.profile,
        input: input,
      );
      emit(
        state.copyWith(
          sending: false,
          followedRunId: id,
          // Each submit starts a run of its own and the daemon keeps no
          // session continuity between runs, so the pane shows this run only.
          messages: <ChatMessage>[
            ChatMessage(role: ChatRole.user, text: input),
          ],
        ),
      );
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
        _onFinished(runId, runState, result, emit);
      default:
        break;
    }
  }

  void _onFinished(
    String runId,
    String runState,
    String? result,
    Emitter<ChatState> emit,
  ) {
    if (_failedStates.contains(runState)) {
      emit(state.copyWith(error: 'run $runId ended: $runState'));
      return;
    }
    final String? reply = result;
    if (reply == null || reply.trim().isEmpty) return;
    emit(
      state.copyWith(
        error: null,
        messages: <ChatMessage>[
          ...state.messages,
          ChatMessage(role: ChatRole.assistant, text: reply),
        ],
      ),
    );
  }

  Future<void> _loadTranscript(String runId, Emitter<ChatState> emit) async {
    if (state.followedRunId != runId) return;
    emit(state.copyWith(loadingTranscript: true, error: null));
    try {
      final List<ChatMessage> messages = await _repository.getTranscript(runId);
      if (state.followedRunId != runId) return;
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
      if (state.followedRunId != runId) return;
      emit(
        state.copyWith(
          loadingTranscript: false,
          unauthorized: true,
          error: error.message,
        ),
      );
    } on ChatError catch (error) {
      if (state.followedRunId != runId) return;
      emit(state.copyWith(loadingTranscript: false, error: error.message));
    } on Object {
      if (state.followedRunId != runId) return;
      emit(state.copyWith(loadingTranscript: false, error: _fallbackError));
    }
  }

  @override
  Future<void> close() async {
    await _busSubscription.cancel();
    await super.close();
  }
}

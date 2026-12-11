// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/chat_repository.dart';
import 'package:alteri_one_app/data/event_mapper.dart';
import 'package:alteri_one_app/domain/app_event.dart';
import 'package:alteri_one_app/domain/chat_error.dart';
import 'package:alteri_one_app/domain/chat_message.dart';
import 'package:alteri_one_app/presentation/chat/chat_bloc.dart';
import 'package:alteri_one_app/presentation/chat/chat_state.dart';
import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MockChatRepository extends Mock implements ChatRepository {}

void main() {
  final DateTime at = DateTime.utc(2026, 12, 7);
  const ChatMessage userMessage = ChatMessage(
    role: ChatRole.user,
    text: 'hello',
  );
  const ChatMessage assistantMessage = ChatMessage(
    role: ChatRole.assistant,
    text: 'hi there',
  );
  const ChatState following = ChatState(
    messages: <ChatMessage>[userMessage],
    followedRunId: 'run-1',
  );

  late _MockChatRepository repository;
  late AppEventBus bus;

  setUp(() {
    repository = _MockChatRepository();
    bus = AppEventBus();
  });

  tearDown(() => bus.close());

  blocTest<ChatBloc, ChatState>(
    'submitting a message creates a chat run, follows it, and loads its '
    'transcript',
    build: () {
      when(
        () => repository.createRun(
          profile: any(named: 'profile'),
          input: any(named: 'input'),
        ),
      ).thenAnswer((_) async => 'run-1');
      when(() => repository.getTranscript('run-1'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      return ChatBloc(repository, bus);
    },
    act: (ChatBloc bloc) =>
        bloc.add(const ChatSubmitted(profile: 'assistant', input: 'hello')),
    expect: () => <Matcher>[
      isA<ChatState>().having((s) => s.sending, 'sending', isTrue),
      isA<ChatState>()
          .having((s) => s.sending, 'sending', isFalse)
          .having((s) => s.followedRunId, 'followedRunId', 'run-1')
          .having((s) => s.messages, 'messages', hasLength(1))
          .having((s) => s.messages.single.role, 'role', ChatRole.user)
          .having((s) => s.messages.single.text, 'text', 'hello'),
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.loadingTranscript, 'loading', isFalse)
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.first.text, 'first text', 'hello')
          .having((s) => s.messages.last.role, 'last role', ChatRole.assistant),
    ],
    verify: (_) {
      verify(() => repository.createRun(profile: 'assistant', input: 'hello'))
          .called(1);
      verify(() => repository.getTranscript('run-1')).called(1);
    },
  );

  blocTest<ChatBloc, ChatState>(
    'a new submit replaces the conversation with the new run',
    build: () {
      when(
        () => repository.createRun(
          profile: any(named: 'profile'),
          input: any(named: 'input'),
        ),
      ).thenAnswer((_) async => 'run-2');
      when(() => repository.getTranscript('run-2'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      return ChatBloc(repository, bus);
    },
    seed: () => following,
    act: (ChatBloc bloc) =>
        bloc.add(const ChatSubmitted(profile: 'assistant', input: 'again')),
    expect: () => <Matcher>[
      isA<ChatState>().having((s) => s.sending, 'sending', isTrue),
      isA<ChatState>()
          .having((s) => s.followedRunId, 'followedRunId', 'run-2')
          .having((s) => s.messages, 'messages', hasLength(1))
          .having((s) => s.messages.single.text, 'text', 'again'),
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.followedRunId, 'followedRunId', 'run-2')
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.first.text, 'first text', 'again')
          .having((s) => s.messages.last.text, 'last text', 'hi there'),
    ],
  );

  blocTest<ChatBloc, ChatState>(
    'a 401 on submit becomes an unauthorized state',
    build: () {
      when(
        () => repository.createRun(
          profile: any(named: 'profile'),
          input: any(named: 'input'),
        ),
      ).thenThrow(const ChatUnauthorizedError());
      return ChatBloc(repository, bus);
    },
    act: (ChatBloc bloc) =>
        bloc.add(const ChatSubmitted(profile: 'assistant', input: 'hello')),
    expect: () => <Matcher>[
      isA<ChatState>().having((s) => s.sending, 'sending', isTrue),
      isA<ChatState>()
          .having((s) => s.sending, 'sending', isFalse)
          .having((s) => s.unauthorized, 'unauthorized', isTrue)
          .having((s) => s.followedRunId, 'followedRunId', isNull)
          .having((s) => s.error, 'error', contains('unauthorized')),
    ],
    verify: (_) {
      verifyNever(() => repository.getTranscript(any()));
    },
  );

  blocTest<ChatBloc, ChatState>(
    'a run started for the followed run loads the transcript snapshot',
    build: () {
      when(() => repository.getTranscript('run-1'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      return ChatBloc(repository, bus);
    },
    seed: () => following,
    act: (ChatBloc bloc) async {
      bus.add(RunStartedEvent(at: at, runId: 'run-1', profile: 'assistant'));
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.loadingTranscript, 'loading', isFalse)
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.first.role, 'first role', ChatRole.user)
          .having((s) => s.messages.last.text, 'last text', 'hi there'),
    ],
  );

  blocTest<ChatBloc, ChatState>(
    'a RunFinished event appends the assistant reply',
    build: () => ChatBloc(repository, bus),
    seed: () => following,
    act: (ChatBloc bloc) async {
      bus.add(
        RunFinishedEvent(
          at: at,
          runId: 'run-1',
          state: 'completed',
          result: 'hi there',
        ),
      );
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<ChatState>()
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.last.role, 'last role', ChatRole.assistant)
          .having((s) => s.messages.last.text, 'last text', 'hi there')
          .having((s) => s.error, 'error', isNull),
    ],
  );

  blocTest<ChatBloc, ChatState>(
    'a reconnect restores the run transcript and keeps the owner messages',
    build: () {
      when(() => repository.getTranscript('run-1'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      return ChatBloc(repository, bus);
    },
    seed: () => following,
    act: (ChatBloc bloc) => bloc.add(const ChatReconnected()),
    expect: () => <Matcher>[
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.first.role, 'first role', ChatRole.user)
          .having((s) => s.messages.first.text, 'first text', 'hello')
          .having((s) => s.messages.last.text, 'last text', 'hi there'),
    ],
    verify: (_) {
      verify(() => repository.getTranscript('run-1')).called(1);
    },
  );

  blocTest<ChatBloc, ChatState>(
    'a failed run sets the error',
    build: () => ChatBloc(repository, bus),
    seed: () => following,
    act: (ChatBloc bloc) async {
      bus.add(RunFinishedEvent(at: at, runId: 'run-1', state: 'failed'));
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<ChatState>()
          .having((s) => s.error, 'error', isNotNull)
          .having((s) => s.messages, 'messages', hasLength(1)),
    ],
  );

  blocTest<ChatBloc, ChatState>(
    'a 401 on the transcript load becomes an unauthorized state',
    build: () {
      when(() => repository.getTranscript('run-1'))
          .thenThrow(const ChatUnauthorizedError());
      return ChatBloc(repository, bus);
    },
    seed: () => following,
    act: (ChatBloc bloc) => bloc.add(const ChatReconnected()),
    expect: () => <Matcher>[
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.unauthorized, 'unauthorized', isTrue)
          .having((s) => s.error, 'error', contains('unauthorized')),
    ],
  );

  test('a run.delta event maps to no chat event and does not fail', () {
    final AgentEventMapper mapper = AgentEventMapper();

    final AppEvent? mapped = mapper.map(
      RunDelta(at: at, runId: 'run-1', text: 'fragment'),
    );

    expect(mapped, isNull);
    expect(mapper.lastSeq, 0);
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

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
    seq: 2,
    taints: <String>['untrusted.web'],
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

  void stubCreate(String runId) => when(
    () => repository.createRun(
      profile: any(named: 'profile'),
      input: any(named: 'input'),
    ),
  ).thenAnswer((_) async => runId);

  blocTest<ChatBloc, ChatState>(
    'submitting shows the message, creates the run, and loads the transcript',
    build: () {
      stubCreate('run-1');
      when(() => repository.getTranscript('run-1'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      return ChatBloc(repository, bus);
    },
    act: (ChatBloc bloc) =>
        bloc.add(const ChatSubmitted(profile: 'assistant', input: 'hello')),
    expect: () => <Matcher>[
      isA<ChatState>()
          .having((s) => s.sending, 'sending', isTrue)
          .having((s) => s.followedRunId, 'followedRunId', isNull)
          .having((s) => s.messages, 'messages', hasLength(1))
          .having((s) => s.messages.single.role, 'role', ChatRole.user)
          .having((s) => s.messages.single.text, 'text', 'hello'),
      isA<ChatState>()
          .having((s) => s.sending, 'sending', isFalse)
          .having((s) => s.followedRunId, 'followedRunId', 'run-1'),
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.loadingTranscript, 'loading', isFalse)
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.first.text, 'first text', 'hello')
          .having((s) => s.messages.last.role, 'last role', ChatRole.assistant)
          .having((s) => s.messages.last.seq, 'last seq', 2)
          .having((s) => s.messages.last.taints, 'taints', <String>[
            'untrusted.web',
          ]),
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
      stubCreate('run-2');
      when(() => repository.getTranscript('run-2'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      return ChatBloc(repository, bus);
    },
    seed: () => following,
    act: (ChatBloc bloc) =>
        bloc.add(const ChatSubmitted(profile: 'assistant', input: 'again')),
    expect: () => <Matcher>[
      isA<ChatState>()
          .having((s) => s.sending, 'sending', isTrue)
          .having((s) => s.followedRunId, 'followedRunId', isNull)
          .having((s) => s.messages, 'messages', hasLength(1))
          .having((s) => s.messages.single.text, 'text', 'again'),
      isA<ChatState>().having((s) => s.followedRunId, 'followedRunId', 'run-2'),
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.followedRunId, 'followedRunId', 'run-2')
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.first.text, 'first text', 'again')
          .having((s) => s.messages.last.text, 'last text', 'hi there'),
    ],
  );

  blocTest<ChatBloc, ChatState>(
    'a 401 on submit becomes an unauthorized state and keeps the message',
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
          .having((s) => s.error, 'error', contains('unauthorized'))
          .having((s) => s.messages, 'messages', hasLength(1))
          .having((s) => s.messages.single.text, 'message', 'hello'),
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
    'a finished run reloads the transcript with the tool turns and the reply',
    build: () {
      when(() => repository.getTranscript('run-1'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      return ChatBloc(repository, bus);
    },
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
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.loadingTranscript, 'loading', isFalse)
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.last.role, 'last role', ChatRole.assistant)
          .having((s) => s.messages.last.text, 'last text', 'hi there')
          .having((s) => s.messages.last.seq, 'last seq', 2)
          .having((s) => s.error, 'error', isNull),
    ],
    verify: (_) {
      verify(() => repository.getTranscript('run-1')).called(1);
    },
  );

  blocTest<ChatBloc, ChatState>(
    'a finished run appends the reply when the transcript load fails',
    build: () {
      when(() => repository.getTranscript('run-1'))
          .thenThrow(const ChatFailure('boom'));
      return ChatBloc(repository, bus);
    },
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
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>().having((s) => s.error, 'load error', 'boom'),
      isA<ChatState>()
          .having((s) => s.messages, 'messages', hasLength(2))
          .having((s) => s.messages.last.role, 'last role', ChatRole.assistant)
          .having((s) => s.messages.last.text, 'last text', 'hi there')
          .having((s) => s.messages.last.taints, 'taints', isNull),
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
    'a failed run reloads first, then sets the error',
    build: () {
      when(() => repository.getTranscript('run-1'))
          .thenAnswer((_) async => <ChatMessage>[]);
      return ChatBloc(repository, bus);
    },
    seed: () => const ChatState(
      messages: <ChatMessage>[userMessage],
      followedRunId: 'run-1',
      error: 'stale failure',
    ),
    act: (ChatBloc bloc) async {
      bus.add(RunFinishedEvent(at: at, runId: 'run-1', state: 'failed'));
      await pumpEventQueue();
    },
    expect: () => <Matcher>[
      isA<ChatState>().having((s) => s.loadingTranscript, 'loading', isTrue),
      isA<ChatState>()
          .having((s) => s.loadingTranscript, 'loading', isFalse)
          .having((s) => s.error, 'error after the load', isNull),
      isA<ChatState>()
          .having((s) => s.error, 'error', 'run run-1 ended: failed')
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

  test(
    'a run.started before the create response still loads the snapshot',
    () async {
      final Completer<String> created = Completer<String>();
      when(
        () => repository.createRun(
          profile: any(named: 'profile'),
          input: any(named: 'input'),
        ),
      ).thenAnswer((_) => created.future);
      when(() => repository.getTranscript('run-1'))
          .thenAnswer((_) async => <ChatMessage>[assistantMessage]);
      final ChatBloc bloc = ChatBloc(repository, bus);
      addTearDown(bloc.close);
      // A pending create keeps a handler alive; complete it before the bloc
      // closes so a failed assertion cannot hang the teardown.
      addTearDown(() {
        if (!created.isCompleted) created.complete('run-1');
      });

      bloc.add(const ChatSubmitted(profile: 'assistant', input: 'hello'));
      await pumpEventQueue();

      expect(bloc.state.sending, isTrue);
      expect(bloc.state.messages.map((ChatMessage m) => m.text), <String>[
        'hello',
      ]);

      // The event arrives while the response is still in flight, so there is no
      // followed run yet and the started handler cannot load anything.
      bus.add(RunStartedEvent(at: at, runId: 'run-1', profile: 'assistant'));
      await pumpEventQueue();
      verifyNever(() => repository.getTranscript(any()));

      created.complete('run-1');
      await pumpEventQueue();

      expect(bloc.state.followedRunId, 'run-1');
      expect(bloc.state.sending, isFalse);
      expect(bloc.state.messages.map((ChatMessage m) => m.text), <String>[
        'hello',
        'hi there',
      ]);
      expect(
        bloc.state.messages.where((ChatMessage m) => m.role == ChatRole.user),
        hasLength(1),
      );
      verify(() => repository.getTranscript('run-1')).called(1);
    },
  );

  test('a replayed run.started and run.finished add the reply once', () async {
    int loads = 0;
    stubCreate('run-1');
    when(() => repository.getTranscript('run-1')).thenAnswer((_) async {
      loads++;
      return loads == 1
          ? const <ChatMessage>[]
          : <ChatMessage>[assistantMessage];
    });
    final ChatBloc bloc = ChatBloc(repository, bus);
    addTearDown(bloc.close);

    bloc.add(const ChatSubmitted(profile: 'assistant', input: 'hello'));
    await pumpEventQueue();
    expect(bloc.state.messages.map((ChatMessage m) => m.text), <String>[
      'hello',
    ]);

    // A reconnect replays both lifecycle events; the transcript already holds
    // the assistant turn, so the result must not be appended a second time.
    bus.add(RunStartedEvent(at: at, runId: 'run-1', profile: 'assistant'));
    bus.add(
      RunFinishedEvent(
        at: at,
        runId: 'run-1',
        state: 'completed',
        result: 'hi there',
      ),
    );
    await pumpEventQueue();

    expect(bloc.state.messages.map((ChatMessage m) => m.text), <String>[
      'hello',
      'hi there',
    ]);
    expect(
      bloc.state.messages.where(
        (ChatMessage m) => m.role == ChatRole.assistant,
      ),
      hasLength(1),
    );
  });

  test('a finished run other than the followed one is ignored', () async {
    stubCreate('run-1');
    when(() => repository.getTranscript('run-1'))
        .thenAnswer((_) async => <ChatMessage>[]);
    final ChatBloc bloc = ChatBloc(repository, bus);
    addTearDown(bloc.close);

    bloc.add(const ChatSubmitted(profile: 'assistant', input: 'hello'));
    await pumpEventQueue();

    bus.add(
      RunFinishedEvent(
        at: at,
        runId: 'run-2',
        state: 'completed',
        result: 'not mine',
      ),
    );
    await pumpEventQueue();

    expect(bloc.state.messages.map((ChatMessage m) => m.text), <String>[
      'hello',
    ]);
    verifyNever(() => repository.getTranscript('run-2'));
    verify(() => repository.getTranscript('run-1')).called(1);
  });

  test('a stale snapshot resolving after the finish cannot drop the reply', () async {
    final Completer<List<ChatMessage>> stale = Completer<List<ChatMessage>>();
    int loads = 0;
    stubCreate('run-1');
    when(() => repository.getTranscript('run-1')).thenAnswer((_) {
      loads++;
      if (loads == 2) return stale.future;
      return Future<List<ChatMessage>>.value(
        loads == 1 ? const <ChatMessage>[] : <ChatMessage>[assistantMessage],
      );
    });
    final ChatBloc bloc = ChatBloc(repository, bus);
    addTearDown(bloc.close);
    // A pending snapshot keeps a handler alive; complete it before the bloc
    // closes so a failed assertion cannot hang the teardown.
    addTearDown(() {
      if (!stale.isCompleted) stale.complete(const <ChatMessage>[]);
    });

    bloc.add(const ChatSubmitted(profile: 'assistant', input: 'hello'));
    await pumpEventQueue();

    // The reconnect load stays pending while the run finishes and reloads.
    bloc.add(const ChatReconnected());
    await pumpEventQueue();
    bus.add(
      RunFinishedEvent(
        at: at,
        runId: 'run-1',
        state: 'completed',
        result: 'hi there',
      ),
    );
    await pumpEventQueue();
    expect(bloc.state.messages.map((ChatMessage m) => m.text), <String>[
      'hello',
      'hi there',
    ]);

    // The older snapshot resolves last; it must not replace the finished view.
    stale.complete(const <ChatMessage>[]);
    await pumpEventQueue();

    expect(bloc.state.messages.map((ChatMessage m) => m.text), <String>[
      'hello',
      'hi there',
    ]);
    expect(bloc.state.loadingTranscript, isFalse);
  });

  test('a run.delta event maps to no chat event and does not fail', () {
    final AgentEventMapper mapper = AgentEventMapper();

    final AppEvent? mapped = mapper.map(
      RunDelta(at: at, runId: 'run-1', text: 'fragment'),
    );

    expect(mapped, isNull);
    expect(mapper.lastSeq, 0);
  });
}

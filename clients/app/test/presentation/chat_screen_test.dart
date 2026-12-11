// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:alteri_one_app/data/app_event_bus.dart';
import 'package:alteri_one_app/data/chat_repository.dart';
import 'package:alteri_one_app/domain/app_event.dart';
import 'package:alteri_one_app/domain/chat_error.dart';
import 'package:alteri_one_app/domain/chat_message.dart';
import 'package:alteri_one_app/presentation/chat/chat_bloc.dart';
import 'package:alteri_one_app/presentation/chat/chat_screen.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _FakeChatRepository implements ChatRepository {
  new({this.transcript = const <ChatMessage>[], this.response});

  final List<ChatMessage> transcript;
  final Future<String>? response;
  final List<String> inputs = <String>[];

  @override
  Future<String> createRun({required String profile, required String input}) {
    inputs.add(input);
    return response ?? Future<String>.value('run-1');
  }

  @override
  Future<List<ChatMessage>> getTranscript(String runId) async => transcript;
}

final class _UnauthorizedChatRepository implements ChatRepository {
  @override
  Future<String> createRun({
    required String profile,
    required String input,
  }) async => throw const ChatUnauthorizedError();

  @override
  Future<List<ChatMessage>> getTranscript(String runId) async =>
      <ChatMessage>[];
}

Widget _pumpChat(WidgetTester tester, ChatBloc bloc) => MaterialApp(
  theme: ThemeData.dark(),
  home: Scaffold(
    body: BlocProvider<ChatBloc>.value(value: bloc, child: const ChatScreen()),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.pump();
  }
}

void main() {
  testWidgets('Send is disabled while the message is empty', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final ChatBloc bloc = ChatBloc(_FakeChatRepository(), bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await tester.pumpWidget(_pumpChat(tester, bloc));
    await tester.pump();

    expect(find.text('No messages yet.'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Send'))
          .onPressed,
      isNull,
    );

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();

    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Send'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('a completed run shows the transcript and the reply once', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final ChatBloc bloc = ChatBloc(_FakeChatRepository(), bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await tester.pumpWidget(_pumpChat(tester, bloc));
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await _settle(tester);

    expect(find.text('hello'), findsOneWidget);

    bus.add(
      RunFinishedEvent(
        at: DateTime.utc(2026, 12, 7),
        runId: 'run-1',
        state: 'completed',
        result: 'hi there',
      ),
    );
    await _settle(tester);

    expect(find.text('hi there'), findsOneWidget);
    expect(find.text('Taint labels: not available'), findsOneWidget);
  });

  testWidgets('the transcript taint labels render like the runs pane', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final ChatBloc bloc = ChatBloc(
      _FakeChatRepository(
        transcript: <ChatMessage>[
          const ChatMessage(
            role: ChatRole.assistant,
            text: 'hi there',
            seq: 2,
            taints: <String>['untrusted.web'],
          ),
        ],
      ),
      bus,
    );
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await tester.pumpWidget(_pumpChat(tester, bloc));
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await _settle(tester);

    bus.add(
      RunFinishedEvent(
        at: DateTime.utc(2026, 12, 7),
        runId: 'run-1',
        state: 'completed',
        result: 'hi there',
      ),
    );
    await _settle(tester);

    expect(find.text('hi there'), findsOneWidget);
    expect(find.text('Taint labels: untrusted.web'), findsOneWidget);
  });

  testWidgets('a rejected token shows the hint and keeps the message', (
    WidgetTester tester,
  ) async {
    final AppEventBus bus = AppEventBus();
    final ChatBloc bloc = ChatBloc(_UnauthorizedChatRepository(), bus);
    addTearDown(bloc.close);
    addTearDown(bus.close);

    await tester.pumpWidget(_pumpChat(tester, bloc));
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await _settle(tester);

    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    expect(find.textContaining('unauthorized'), findsOneWidget);
    expect(find.text('hello'), findsOneWidget);
  });

  testWidgets(
    'Enter during a pending submit keeps the text and sends nothing',
    (WidgetTester tester) async {
      final Completer<String> created = Completer<String>();
      final AppEventBus bus = AppEventBus();
      final _FakeChatRepository repository = _FakeChatRepository(
        response: created.future,
      );
      final ChatBloc bloc = ChatBloc(repository, bus);
      addTearDown(bloc.close);
      addTearDown(bus.close);
      // A pending create keeps a handler alive; complete it before the bloc
      // closes so a failed assertion cannot hang the teardown.
      addTearDown(() {
        if (!created.isCompleted) created.complete('run-1');
      });

      await tester.pumpWidget(_pumpChat(tester, bloc));
      await tester.enterText(find.byType(TextField), 'first');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await _settle(tester);

      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );

      await tester.enterText(find.byType(TextField), 'second');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);

      expect(repository.inputs, <String>['first']);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'second',
      );

      created.complete('run-1');
      await _settle(tester);
    },
  );
}

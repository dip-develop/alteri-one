// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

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
  @override
  Future<String> createRun({
    required String profile,
    required String input,
  }) async => 'run-1';

  @override
  Future<List<ChatMessage>> getTranscript(String runId) async =>
      <ChatMessage>[];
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

  testWidgets('a completed run shows the assistant reply', (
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
    await tester.pump();
    await tester.pump();

    expect(find.text('hello'), findsOneWidget);

    bus.add(
      RunFinishedEvent(
        at: DateTime.utc(2026, 12, 7),
        runId: 'run-1',
        state: 'completed',
        result: 'hi there',
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('hi there'), findsOneWidget);
  });

  testWidgets('a rejected token shows the unauthorized hint', (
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
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    expect(find.textContaining('unauthorized'), findsOneWidget);
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/chat_message.dart';
import 'chat_bloc.dart';
import 'chat_state.dart';

/// The chat pane: the conversation, the profile chooser, the message field, and
/// the Send button.
///
/// Send is disabled while the message is empty or a run is being created. The
/// owner's message appears as soon as it is submitted, before the daemon
/// answers, and the transcript is merged into it rather than replacing it;
/// nothing survives an app restart (docs/spec/clients-cli.md, section 20).
final class ChatScreen extends StatefulWidget {
  /// Creates the chat pane.
  const new({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

final class _ChatScreenState extends State<ChatScreen> {
  static const List<String> _profiles = <String>['assistant'];

  final TextEditingController _input = TextEditingController();
  String _profile = _profiles.first;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    // Enter reaches here directly, so the same gate as the button applies: a
    // submit during a create would be dropped yet still clear the field.
    final ChatBloc bloc = context.read<ChatBloc>();
    if (bloc.state.sending) return;
    final String input = _input.text.trim();
    if (input.isEmpty) return;
    bloc.add(ChatSubmitted(profile: _profile, input: input));
    _input.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ChatBloc, ChatState>(
      builder: (context, state) {
        final ThemeData theme = Theme.of(context);
        final bool canSend = _input.text.trim().isNotEmpty && !state.sending;
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('Chat', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              Expanded(child: _Conversation(state: state)),
              if (state.loadingTranscript) const LinearProgressIndicator(),
              if (state.error != null) ...<Widget>[
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    if (state.unauthorized) ...<Widget>[
                      Icon(
                        Icons.lock_outline,
                        size: 16,
                        color: theme.colorScheme.error,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        state.error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  DropdownButton<String>(
                    value: _profile,
                    onChanged: (String? value) {
                      if (value != null) {
                        setState(() {
                          _profile = value;
                        });
                      }
                    },
                    items: <DropdownMenuItem<String>>[
                      for (final String profile in _profiles)
                        DropdownMenuItem<String>(
                          value: profile,
                          child: Text(profile),
                        ),
                    ],
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _input,
                      decoration: const InputDecoration(hintText: 'Message'),
                      onChanged: (String value) => setState(() {}),
                      onSubmitted: (String value) => _submit(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: canSend ? _submit : null,
                    child: Text(state.sending ? 'Sending...' : 'Send'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

final class _Conversation extends StatelessWidget {
  const new({required this.state});

  final ChatState state;

  @override
  Widget build(BuildContext context) {
    if (state.messages.isEmpty && !state.loadingTranscript) {
      return const Text('No messages yet.');
    }
    return ListView(
      children: <Widget>[
        for (final ChatMessage message in state.messages)
          _MessageTile(message: message),
      ],
    );
  }
}

final class _MessageTile extends StatelessWidget {
  const new({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(_label(message.role), style: theme.textTheme.labelLarge),
          if (message.text.isNotEmpty) Text(message.text),
          for (final ChatToolCall call in message.toolCalls)
            Text(_describeCall(call)),
          for (final ChatToolResult result in message.toolResults)
            Text(_describeResult(result)),
          if (message.role != ChatRole.user)
            Text(
              _taintLabels(message.taints),
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  static String _label(ChatRole role) => switch (role) {
    ChatRole.system => 'System',
    ChatRole.user => 'You',
    ChatRole.assistant => 'Assistant',
    ChatRole.tool => 'Tool',
  };

  static String _taintLabels(List<String>? taints) {
    if (taints == null) return 'Taint labels: not available';
    return taints.isEmpty
        ? 'Taint labels: none'
        : 'Taint labels: ${taints.join(', ')}';
  }

  static String _describeCall(ChatToolCall call) {
    final Object? input = call.input;
    if (call.malformed) return 'tool call: ${call.name} (malformed)';
    return input == null
        ? 'tool call: ${call.name}'
        : 'tool call: ${call.name} $input';
  }

  static String _describeResult(ChatToolResult result) {
    final String? error = result.error;
    return error == null
        ? 'tool result: ${result.value}'
        : 'tool error: $error';
  }
}

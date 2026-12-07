// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// One transcript entry of the test run.
TranscriptEntry _entry(
  int seq,
  Message message, {
  Set<UntrustedSource> taints = const {},
}) => TranscriptEntry(
  RunId('run-compact'),
  seq,
  message,
  taints,
  DateTime.utc(2026),
);

/// A long transcript: goals and an open item in the older turns, filler tool
/// traffic, and two untrusted tool results that taint part of the range.
List<TranscriptEntry> _longTranscript() => [
  _entry(
    1,
    Message.system(
      'Goal: fix the failing test in widget_test.dart.\n'
      'Goal: keep the public API stable.\n'
      'Open item: decide whether to bump the SDK constraint.',
    ),
  ),
  _entry(2, Message.user('start working')),
  _entry(
    3,
    Message.toolResults([ToolResultBlock.ok('c1', 'x' * 400)]),
    taints: {UntrustedSource('web__fetch')},
  ),
  _entry(
    4,
    Message.assistant('read the failing test'),
    taints: {UntrustedSource('workspace__read')},
  ),
  _entry(5, Message.toolResults([ToolResultBlock.ok('c2', 'y' * 400)])),
  _entry(6, Message.assistant('still investigating')),
  _entry(7, Message.toolResults([ToolResultBlock.ok('c3', 'z' * 400)])),
  _entry(8, Message.user('keep going')),
];

void main() {
  group('context compaction', () {
    test('compacts through the LlmPort and keeps the taint union', () async {
      final scripted =
          'Summary of earlier turns:\n'
          'Goal: fix the failing test in widget_test.dart.\n'
          'Goal: keep the public API stable.\n'
          'Open item: decide whether to bump the SDK constraint.';
      final llm = _ScriptedLlm(scripted);

      final compacted = await compact(
        messages: _longTranscript(),
        llm: llm,
        windowTokens: 400,
      );

      expect(llm.calls, 1, reason: 'the summary is produced by the model');
      expect(
        llm.requests.single.map((m) => m.role),
        containsAll(<MessageRole>[MessageRole.system, MessageRole.user]),
      );
      expect(compacted.event!.summary, scripted);
      expect(compacted.messages.first.text, scripted);
      expect(compacted.event!.fromSeq, 1);
      expect(compacted.event!.toSeq, 4);
      // Exactly the union of the labels of the summarized range: web__fetch on
      // the tool result, workspace__read on the assistant turn.
      expect(
        compacted.event!.taints.map((t) => t.value),
        unorderedEquals(['web__fetch', 'workspace__read']),
      );
      // The most recent four entries are kept after the summary entry.
      expect(compacted.messages, hasLength(5));
      expect(compacted.messages.skip(1).map((m) => m.text), [
        '',
        'still investigating',
        '',
        'keep going',
      ]);
    });

    test('falls back to the extractive summary when the model returns '
        'nothing', () async {
      final compacted = await compact(
        messages: _longTranscript(),
        llm: _ScriptedLlm('  \n '),
        windowTokens: 400,
      );

      expect(compacted.event!.summary, contains('Goal: fix the failing'));
      expect(compacted.event!.summary, contains('Goal: keep the public API'));
      expect(
        compacted.event!.summary,
        contains('Open item: decide whether to bump the SDK constraint'),
      );
      expect(
        compacted.event!.taints.map((t) => t.value),
        unorderedEquals(['web__fetch', 'workspace__read']),
      );
    });

    test('falls back when the summary call throws', () async {
      final compacted = await compact(
        messages: _longTranscript(),
        llm: _ThrowingLlm(),
        windowTokens: 400,
      );

      // A summary failure is not a run failure: the extractive summary is used.
      expect(compacted.event!.summary, contains('Goal: fix the failing'));
      expect(
        compacted.event!.taints.map((t) => t.value),
        unorderedEquals(['web__fetch', 'workspace__read']),
      );
    });

    test('does not compact below the trigger', () async {
      final transcript = _longTranscript();
      final llm = _ScriptedLlm('unused');

      final compacted = await compact(
        messages: transcript,
        llm: llm,
        windowTokens: 100_000,
      );

      expect(llm.calls, 0, reason: 'no summary is produced below the trigger');
      expect(compacted.messages, transcript.map((e) => e.message));
      expect(compacted.event, isNull);
    });

    test('an empty range taints nothing', () async {
      // The trigger fires, but the transcript is no longer than keepRecent, so
      // there is no older range to summarize and no label to propagate.
      final transcript = [
        _entry(
          1,
          Message.user('a' * 400),
          taints: {UntrustedSource('web__fetch')},
        ),
        _entry(
          2,
          Message.user('b' * 400),
          taints: {UntrustedSource('workspace__read')},
        ),
        _entry(3, Message.user('c' * 400)),
      ];

      final compacted = await compact(
        messages: transcript,
        llm: _ScriptedLlm('unused'),
        windowTokens: 100,
      );

      expect(compacted.event, isNull);
      expect(compacted.messages, transcript.map((e) => e.message));
    });

    test('extractive summary keeps goal and open-item lines verbatim', () {
      final range = [
        _entry(
          1,
          Message.system(
            'Goal: ship the compaction module.\n'
            'Open item: decide whether to bump the SDK constraint.\n'
            'some other discussion that is reduced to a digest',
          ),
        ),
        _entry(2, Message.assistant('more discussion')),
      ];

      final lines = extractiveSummary(range).split('\n');

      expect(lines, contains('Goal: ship the compaction module.'));
      expect(
        lines,
        contains('Open item: decide whether to bump the SDK constraint.'),
      );
      expect(lines, contains('Earlier activity: 2 turns.'));
    });
  });
}

/// A [LlmPort] that returns [reply] on every call and records the requests.
final class _ScriptedLlm implements LlmPort {
  new(this.reply);

  final String reply;
  int calls = 0;
  final List<List<Message>> requests = <List<Message>>[];

  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
  }) async {
    calls++;
    requests.add(List.of(messages));
    return Turn(reply, Message.assistant(reply), const []);
  }
}

/// A [LlmPort] whose summarization call fails.
final class _ThrowingLlm implements LlmPort {
  @override
  Future<Turn> complete({
    required List<Message> messages,
    required List<ToolSpec> tools,
    required int maxOutputTokens,
  }) async => throw StateError('provider down');
}

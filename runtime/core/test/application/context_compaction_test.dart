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

/// One recorded compaction item of the test run.
CompactionEntry _item(
  int seq,
  Message message, {
  Set<UntrustedSource> taints = const {},
}) => CompactionEntry.recorded(_entry(seq, message, taints: taints));

/// A long transcript: goals and an open item in the older turns, filler tool
/// traffic, and two untrusted tool results that taint part of the range.
List<CompactionEntry> _longTranscript() => [
  _item(
    1,
    Message.system(
      'Goal: fix the failing test in widget_test.dart.\n'
      'Goal: keep the public API stable.\n'
      'Open item: decide whether to bump the SDK constraint.',
    ),
  ),
  _item(2, Message.user('start working')),
  _item(
    3,
    Message.toolResults([ToolResultBlock.ok('c1', 'x' * 400)]),
    taints: {UntrustedSource('web__fetch')},
  ),
  _item(
    4,
    Message.assistant('read the failing test'),
    taints: {UntrustedSource('workspace__read')},
  ),
  _item(5, Message.toolResults([ToolResultBlock.ok('c2', 'y' * 400)])),
  _item(6, Message.assistant('still investigating')),
  _item(7, Message.toolResults([ToolResultBlock.ok('c3', 'z' * 400)])),
  _item(8, Message.user('keep going')),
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
        _item(
          1,
          Message.user('a' * 400),
          taints: {UntrustedSource('web__fetch')},
        ),
        _item(
          2,
          Message.user('b' * 400),
          taints: {UntrustedSource('workspace__read')},
        ),
        _item(3, Message.user('c' * 400)),
      ];

      final compacted = await compact(
        messages: transcript,
        llm: _ScriptedLlm('unused'),
        windowTokens: 100,
      );

      expect(compacted.event, isNull);
      expect(compacted.messages, transcript.map((e) => e.message));
    });

    test('a non-positive window never compacts', () async {
      final llm = _ScriptedLlm('unused');

      expect(compactionTriggered([Message.user('hello')], 0), isFalse);
      expect(compactionTriggered([Message.user('hello')], -5), isFalse);
      final compacted = await compact(
        messages: _longTranscript(),
        llm: llm,
        windowTokens: 0,
      );
      expect(compacted.event, isNull);
      expect(llm.calls, 0);
    });

    test('summarizes tool-result turns through both paths', () {
      final range = [
        _item(
          1,
          Message.toolResults([
            ToolResultBlock.ok('c1', 'the tool found the failing test'),
          ]),
        ),
      ];

      expect(
        summarizationPrompt(range).last.text,
        contains('the tool found the failing test'),
      );
      expect(
        extractiveSummary(range),
        contains('the tool found the failing test'),
      );

      // The summary keeps only a bounded snippet of a large result.
      final long = extractiveSummary([
        _item(2, Message.toolResults([ToolResultBlock.ok('c2', 'y' * 1000)])),
      ]);
      expect(long, contains('…'));
      expect(long.length, lessThan(400));
    });

    test('a second merge keeps the earlier summary taints', () async {
      final llm = _ScriptedLlm('summary');
      final transcript = [
        _item(1, Message.user('one' * 200), taints: {UntrustedSource('alpha')}),
        _item(2, Message.user('two' * 200)),
        _item(3, Message.user('three' * 200)),
        _item(4, Message.user('four' * 200)),
        _item(5, Message.user('five' * 200), taints: {UntrustedSource('beta')}),
        _item(6, Message.user('six' * 200)),
      ];

      final first = await compact(
        messages: transcript,
        llm: llm,
        windowTokens: 100,
        keepRecent: 2,
      );
      expect(first.event!.taints.map((t) => t.value), ['alpha']);

      final second = await compact(
        messages: [
          ...first.entries,
          _item(7, Message.user('seven' * 200)),
          _item(8, Message.user('eight' * 200)),
        ],
        llm: llm,
        windowTokens: 100,
        keepRecent: 2,
      );

      expect(second.event, isNotNull);
      // The second range contains the first summary, so its taint union must
      // keep the earlier label as well as the newer one.
      expect(
        second.event!.taints.map((t) => t.value),
        unorderedEquals(['alpha', 'beta']),
      );
      expect(
        second.entries.first.taints.map((t) => t.value),
        unorderedEquals(['alpha', 'beta']),
      );
    });

    test(
      'does not re-summarize when only the previous summary is eligible',
      () async {
        final llm = _ScriptedLlm('summary');
        final first = await compact(
          messages: _longTranscript(),
          llm: llm,
          windowTokens: 100,
          keepRecent: 2,
        );
        expect(first.event, isNotNull);
        final callsAfterFirst = llm.calls;

        final second = await compact(
          messages: first.entries,
          llm: llm,
          windowTokens: 100,
          keepRecent: 2,
        );

        expect(second.event, isNull);
        expect(llm.calls, callsAfterFirst);
      },
    );

    test('extractive summary keeps goal and open-item lines verbatim', () {
      final range = [
        _item(
          1,
          Message.system(
            'Goal: ship the compaction module.\n'
            'Open item: decide whether to bump the SDK constraint.\n'
            'some other discussion that is reduced to a digest',
          ),
        ),
        _item(2, Message.assistant('more discussion')),
      ];

      final lines = extractiveSummary(range).split('\n');

      expect(lines, contains('Goal: ship the compaction module.'));
      expect(
        lines,
        contains('Open item: decide whether to bump the SDK constraint.'),
      );
      expect(lines, contains('Earlier activity: 2 lines.'));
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
    Map<String, Object?>? outputSchema,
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
    Map<String, Object?>? outputSchema,
  }) async => throw StateError('provider down');
}

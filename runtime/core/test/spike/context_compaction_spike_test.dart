// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// M6 Step 1 / T18 regression: the context-compaction design
/// (docs/spec/storage.md, section 15.7; docs/spikes/m6-context-compaction.md).
///
/// The mechanics now live in the production module
/// `application/agent/context_compaction.dart`; this file keeps the original
/// spike scenario as a thin regression test of the recorded design:
///
/// 1. the summary is produced through the same [LlmPort] seam the loop uses;
/// 2. the summary preserves the stated goals and open items;
/// 3. the summarized message range keeps its untrusted labels (section 15.7).
library;

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

/// One recorded transcript item of the spike run.
CompactionEntry _entry(
  int seq,
  Message message, {
  Set<UntrustedSource> taints = const {},
}) => CompactionEntry.recorded(
  TranscriptEntry(RunId('run-spike'), seq, message, taints, DateTime.utc(2026)),
);

/// A long synthetic transcript: goals and open items in the older turns, filler
/// tool traffic, and one untrusted tool result that taints part of the range.
List<CompactionEntry> _longTranscript() {
  final untrusted = UntrustedSource('web__fetch');
  return [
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
      taints: {untrusted},
    ),
    _entry(4, Message.assistant('read the failing test')),
    _entry(5, Message.toolResults([ToolResultBlock.ok('c2', 'y' * 400)])),
    _entry(6, Message.assistant('still investigating')),
    _entry(7, Message.toolResults([ToolResultBlock.ok('c3', 'z' * 400)])),
    _entry(8, Message.user('keep going')),
  ];
}

void main() {
  group('context compaction spike (T18)', () {
    test(
      'summarizes through a fake LlmPort and preserves goals and open items',
      () async {
        final transcript = _longTranscript();
        // A scripted model summary that a real model would produce: it
        // restates the goals and open item. The fake stands in for the model;
        // the test asserts the seam carries the summary through unchanged.
        final scripted =
            'Summary of earlier turns:\n'
            'Goal: fix the failing test in widget_test.dart.\n'
            'Goal: keep the public API stable.\n'
            'Open item: decide whether to bump the SDK constraint.';
        final llm = _ScriptedLlm(scripted);

        final compacted = await compact(
          messages: transcript,
          llm: llm,
          windowTokens: 400,
        );

        expect(llm.calls, 1, reason: 'the summary is produced by the model');
        expect(
          llm.requests.single.map((m) => m.role),
          containsAll(<MessageRole>[MessageRole.system, MessageRole.user]),
        );
        expect(compacted.event!.summary, scripted);
        expect(compacted.event!.summary, contains('Goal: fix the failing'));
        expect(compacted.event!.summary, contains('Goal: keep the public API'));
        expect(
          compacted.event!.summary,
          contains('Open item: decide whether to bump the SDK constraint'),
        );

        // The summarized range keeps its untrusted label (section 15.7).
        expect(compacted.event!.fromSeq, 1);
        expect(compacted.event!.toSeq, 4);
        expect(compacted.event!.taints.map((t) => t.value), ['web__fetch']);
        // The most recent entries are kept verbatim.
        expect(compacted.messages, hasLength(5));
        expect(compacted.messages.skip(1).map((m) => m.text), [
          '',
          'still investigating',
          '',
          'keep going',
        ]);
      },
    );

    test(
      'falls back to an extractive summary when the model returns nothing',
      () async {
        final llm = _ScriptedLlm('   ');

        final compacted = await compact(
          messages: _longTranscript(),
          llm: llm,
          windowTokens: 400,
        );

        // The extractive fallback preserves goals and open items verbatim.
        expect(compacted.event!.summary, contains('Goal: fix the failing'));
        expect(compacted.event!.summary, contains('Goal: keep the public API'));
        expect(
          compacted.event!.summary,
          contains('Open item: decide whether to bump the SDK constraint'),
        );
        expect(compacted.event!.taints.map((t) => t.value), ['web__fetch']);
      },
    );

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

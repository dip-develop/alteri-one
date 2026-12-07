// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:hive_ce/hive.dart';

import '../../domain/approval_record.dart';
import '../../domain/checkpoint.dart';
import '../../domain/compaction.dart';
import '../../domain/host_effect.dart';
import '../../domain/ids.dart';
import '../../domain/invocation.dart';
import '../../domain/lifecycle_record.dart';
import '../../domain/messages.dart';
import '../../domain/model_call.dart';
import '../../domain/policy.dart';
import '../../domain/ports/journal_port.dart';
import '../../domain/transcript.dart';
import 'hive_transcript_store.dart';

/// Hive-backed implementation of [JournalPort].
///
/// One `steps` box holds tool-invocation, model-call, run-lifecycle,
/// host-effect, and compaction records, told apart by a `kind` discriminator
/// and ordered by the shared `seq` counter (docs/spec/storage.md, section
/// 15.1). The `approvals` box holds one [ApprovalRecord] per approval
/// request, keyed `appr:{id}`.
final class HiveJournal implements JournalPort {
  new _(this._meta, this._steps, this._approvals, this._transcripts);

  /// Kind discriminator for tool-invocation records.
  static const String _toolKind = 'tool';

  /// Kind discriminator for model-call records.
  static const String _modelKind = 'model';

  /// Kind discriminator for run-lifecycle records.
  static const String _lifecycleKind = 'lifecycle';

  /// Kind discriminator for denied extension host-call records.
  static const String _hostCallKind = 'host_call';

  /// Kind discriminator for host-effect records (invariant 5).
  static const String _hostEffectKind = 'host_effect';

  /// Kind discriminator for context-compaction records (section 15.7).
  static const String _compactionKind = 'compaction';

  /// Metadata box (sequence counter).
  final Box<String> _meta;

  /// Lazy box holding the journaled tool and model records.
  final LazyBox<String> _steps;

  /// Box holding the approval records (docs/spec/storage.md, section 15.1).
  ///
  /// A normal `Box`, not a `LazyBox`: an approval is small and is read while
  /// the owner is waiting, so keeping it in memory is cheap. Encryption of
  /// this box is deferred with the keyring (spike T19, docs/spec/storage.md
  /// section 15.4); until then it holds plaintext.
  final Box<String> _approvals;

  /// The transcript, artifact, and checkpoint store (ADR-0029).
  ///
  /// The journal delegates the transcript and checkpoint methods to this one
  /// store, so the daemon reads a run's transcript through the journal it
  /// already holds and there is a single `artifacts` directory.
  final HiveTranscriptStore _transcripts;

  /// Opens (or creates) a journal stored under [directory].
  static Future<HiveJournal> open(String directory) async {
    Hive.init(directory);
    final meta = await Hive.openBox<String>('meta');
    final steps = await Hive.openLazyBox<String>('steps');
    final approvals = await Hive.openBox<String>('approvals');
    final transcripts = await HiveTranscriptStore.open(directory);
    return HiveJournal._(meta, steps, approvals, transcripts);
  }

  Future<void> close() async {
    await _meta.close();
    await _steps.close();
    await _approvals.close();
    await _transcripts.close();
  }

  int get _seq => int.parse(_meta.get('seq', defaultValue: '0')!);

  Future<int> _nextSeq() async {
    final next = _seq + 1;
    await _meta.put('seq', next.toString());
    // The step record is append-only, so the counter must reach the disk
    // before the record is written. A crash in between may skip a `seq`, which
    // is harmless; reusing one would overwrite an existing record
    // (docs/spec/storage.md, 15.1 and 15.2).
    await _meta.flush();
    return next;
  }

  String _key(RunId runId, int seq) =>
      '${runId.value}:${seq.toString().padLeft(12, '0')}';

  static String _approvalKey(ApprovalId id) => 'appr:${id.value}';

  /// Writes one `kind: lifecycle` record and returns its `seq`
  /// (docs/spec/storage.md, section 15.2).
  Future<int> _writeLifecycle(
    RunId runId,
    LifecycleEvent event,
    DateTime at, {
    String? profile,
    String? state,
    String? result,
    ApprovalId? approvalId,
    String? tool,
    bool? granted,
  }) async {
    final seq = await _nextSeq();
    final record = <String, Object?>{
      'v': 1,
      'kind': _lifecycleKind,
      'seq': seq,
      'runId': runId.value,
      'event': event.name,
      'at': at.toIso8601String(),
      'profile': profile,
      'state': state,
      'result': result,
      'approvalId': approvalId?.value,
      'tool': tool,
      'granted': granted,
    };
    await _steps.put(_key(runId, seq), jsonEncode(record));
    await _steps.flush();
    return seq;
  }

  @override
  Future<int> runStarted(RunId runId, String profile) => _writeLifecycle(
    runId,
    LifecycleEvent.runStarted,
    DateTime.now().toUtc(),
    profile: profile,
  );

  @override
  Future<int> runFinished(RunId runId, String state, String? result) =>
      _writeLifecycle(
        runId,
        LifecycleEvent.runFinished,
        DateTime.now().toUtc(),
        state: state,
        result: result,
      );

  @override
  Future<int> started(RunId runId, String tool, Risk risk) async {
    final seq = await _nextSeq();
    final now = DateTime.now();
    final record = <String, Object?>{
      'v': 1,
      'kind': _toolKind,
      'seq': seq,
      'runId': runId.value,
      'tool': tool,
      'risk': risk.name,
      'status': InvocationStatus.started.name,
      'at': now.toIso8601String(),
      'error': null,
    };
    await _steps.put(_key(runId, seq), jsonEncode(record));
    await _steps.flush();
    return seq;
  }

  @override
  Future<int> modelStarted(RunId runId) async {
    final seq = await _nextSeq();
    final now = DateTime.now();
    final record = <String, Object?>{
      'v': 1,
      'kind': _modelKind,
      'seq': seq,
      'runId': runId.value,
      'status': InvocationStatus.started.name,
      'at': now.toIso8601String(),
      'error': null,
    };
    await _steps.put(_key(runId, seq), jsonEncode(record));
    await _steps.flush();
    return seq;
  }

  @override
  Future<void> denied(
    RunId runId,
    String tool,
    Risk risk,
    String reason,
  ) async {
    final seq = await _nextSeq();
    final now = DateTime.now();
    final record = <String, Object?>{
      'v': 1,
      'kind': _toolKind,
      'seq': seq,
      'runId': runId.value,
      'tool': tool,
      'risk': risk.name,
      'status': InvocationStatus.denied.name,
      'at': now.toIso8601String(),
      'error': reason,
    };
    await _steps.put(_key(runId, seq), jsonEncode(record));
    await _steps.flush();
  }

  @override
  Future<void> hostCallDenied(
    String extensionId,
    String operation,
    String permission,
  ) async {
    final seq = await _nextSeq();
    final record = <String, Object?>{
      'v': 1,
      'kind': _hostCallKind,
      'seq': seq,
      'extensionId': extensionId,
      'operation': operation,
      'permission': permission,
      'at': DateTime.now().toUtc().toIso8601String(),
    };
    // Host-call denials are not tied to a run, so they get their own key
    // prefix; the run-scoped readers filter by `runId:` and never see them.
    await _steps.put(
      'host_call:${seq.toString().padLeft(12, '0')}',
      jsonEncode(record),
    );
    await _steps.flush();
  }

  @override
  Future<void> finished(
    RunId runId,
    int seq,
    InvocationStatus status,
    String? error,
  ) async {
    final key = _key(runId, seq);
    final existingRaw = await _steps.get(key);
    if (existingRaw == null) {
      throw StateError('No journal entry for $key');
    }
    final existing = jsonDecode(existingRaw) as Map<String, dynamic>;
    existing['status'] = status.name;
    existing['error'] = error;
    await _steps.put(key, jsonEncode(existing));
    await _steps.flush();
  }

  @override
  Future<int> approvalRequested(
    RunId runId,
    ApprovalId id,
    String tool,
    DateTime deadline,
  ) async {
    final record = <String, Object?>{
      'v': 1,
      'id': id.value,
      'runId': runId.value,
      'tool': tool,
      'requestedAt': DateTime.now().toUtc().toIso8601String(),
      'deadline': deadline.toIso8601String(),
      'granted': null,
      'decidedAt': null,
      'reason': null,
    };
    // Written and flushed before the owner is prompted: the audit record must
    // exist before the side effect (the prompt) it guards
    // (docs/spec/storage.md, section 15.2).
    await _approvals.put(_approvalKey(id), jsonEncode(record));
    await _approvals.flush();
    // The lifecycle record carries the `seq` the event is published with; it
    // is written before the prompt as well, so the published position is
    // already on disk (docs/spec/api.md, section 16.4).
    return await _writeLifecycle(
      runId,
      LifecycleEvent.approvalRequested,
      DateTime.now().toUtc(),
      approvalId: id,
      tool: tool,
    );
  }

  @override
  Future<int> approvalResolved(
    ApprovalId id, {
    required bool granted,
    required String reason,
    DateTime? at,
  }) async {
    final key = _approvalKey(id);
    final existingRaw = _approvals.get(key);
    if (existingRaw == null) {
      throw StateError('No approval record for $key');
    }
    final existing = jsonDecode(existingRaw) as Map<String, dynamic>;
    existing['granted'] = granted;
    existing['decidedAt'] = (at ?? DateTime.now().toUtc()).toIso8601String();
    existing['reason'] = reason;
    await _approvals.put(key, jsonEncode(existing));
    await _approvals.flush();
    return await _writeLifecycle(
      RunId(existing['runId'] as String),
      LifecycleEvent.approvalResolved,
      at ?? DateTime.now().toUtc(),
      approvalId: id,
      granted: granted,
    );
  }

  @override
  Future<ApprovalRecord?> approvalById(ApprovalId id) async {
    final raw = _approvals.get(_approvalKey(id));
    if (raw == null) return null;
    return _approvalFromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  @override
  Future<List<ApprovalRecord>> approvalsForRun(RunId runId) async {
    final result = <ApprovalRecord>[];
    for (final key in _approvals.keys) {
      final raw = _approvals.get(key as String);
      if (raw == null) continue;
      final record = _approvalFromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (record.runId == runId) result.add(record);
    }
    result.sort(
      (a, b) => a.requestedAt.compareTo(b.requestedAt) != 0
          ? a.requestedAt.compareTo(b.requestedAt)
          : a.id.value.compareTo(b.id.value),
    );
    return result;
  }

  /// Decodes one approval record.
  static ApprovalRecord _approvalFromJson(Map<String, dynamic> json) {
    final granted = json['granted'] as bool?;
    final decidedAt = json['decidedAt'] as String?;
    return ApprovalRecord(
      ApprovalId(json['id'] as String),
      RunId(json['runId'] as String),
      json['tool'] as String,
      DateTime.parse(json['requestedAt'] as String),
      DateTime.parse(json['deadline'] as String),
      granted,
      decidedAt == null ? null : DateTime.parse(decidedAt),
      json['reason'] as String?,
    );
  }

  /// The kind of [json]. A record written before the discriminator existed has
  /// no kind and is a tool invocation (docs/spec/storage.md, 15.1).
  String _kindOf(Map<String, dynamic> json) =>
      json['kind'] as String? ?? _toolKind;

  /// Decoded records of [runId] whose kind is [kind], in `seq` order.
  Future<List<Map<String, dynamic>>> _recordsForRun(
    RunId runId,
    String kind,
  ) async {
    final prefix = '${runId.value}:';
    final result = <Map<String, dynamic>>[];
    for (final key in _steps.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(prefix)) {
        continue;
      }
      final raw = await _steps.get(keyStr);
      if (raw == null) {
        continue;
      }
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (_kindOf(json) != kind) {
        continue;
      }
      result.add(json);
    }
    result.sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));
    return result;
  }

  @override
  Future<List<Invocation>> forRun(RunId runId) async {
    final records = await _recordsForRun(runId, _toolKind);
    return [
      for (final json in records)
        Invocation(
          json['seq'] as int,
          RunId(json['runId'] as String),
          json['tool'] as String,
          Risk.values.byName(json['risk'] as String),
          InvocationStatus.values.byName(json['status'] as String),
          DateTime.parse(json['at'] as String),
          json['error'] as String?,
        ),
    ];
  }

  @override
  Future<List<ModelCall>> modelCallsForRun(RunId runId) async {
    final records = await _recordsForRun(runId, _modelKind);
    return [
      for (final json in records)
        ModelCall(
          json['seq'] as int,
          RunId(json['runId'] as String),
          InvocationStatus.values.byName(json['status'] as String),
          DateTime.parse(json['at'] as String),
          json['error'] as String?,
        ),
    ];
  }

  @override
  Future<List<LifecycleRecord>> lifecycleAfter(int seq) async {
    final result = <LifecycleRecord>[];
    for (final key in _steps.keys) {
      final raw = await _steps.get(key as String);
      if (raw == null) continue;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (_kindOf(json) != _lifecycleKind) continue;
      if ((json['seq'] as int) <= seq) continue;
      result.add(_lifecycleFromJson(json));
    }
    result.sort((a, b) => a.seq.compareTo(b.seq));
    return result;
  }

  /// Decodes one run-lifecycle record.
  static LifecycleRecord _lifecycleFromJson(Map<String, dynamic> json) {
    final approvalId = json['approvalId'] as String?;
    return LifecycleRecord(
      seq: json['seq'] as int,
      runId: RunId(json['runId'] as String),
      event: LifecycleEvent.values.byName(json['event'] as String),
      at: DateTime.parse(json['at'] as String),
      profile: json['profile'] as String?,
      state: json['state'] as String?,
      result: json['result'] as String?,
      approvalId: approvalId == null ? null : ApprovalId(approvalId),
      tool: json['tool'] as String?,
      granted: json['granted'] as bool?,
    );
  }

  @override
  Future<int> appendHostEffect(
    RunId runId,
    HostEffectOp op,
    String path,
    Risk risk, {
    String? beforeHash,
    String? afterHash,
  }) async {
    final seq = await _nextSeq();
    final record = <String, Object?>{
      'v': 1,
      'kind': _hostEffectKind,
      'seq': seq,
      'runId': runId.value,
      'op': op.name,
      'path': path,
      'risk': risk.name,
      'beforeHash': beforeHash,
      'afterHash': afterHash,
      'at': DateTime.now().toUtc().toIso8601String(),
    };
    // Written and flushed before the effect runs (invariant 5); a failure
    // propagates so the caller never reaches the effect (fail-closed).
    await _steps.put(_key(runId, seq), jsonEncode(record));
    await _steps.flush();
    return seq;
  }

  @override
  Future<List<HostEffectRecord>> hostEffectsForRun(RunId runId) async {
    final records = await _recordsForRun(runId, _hostEffectKind);
    return [
      for (final json in records)
        HostEffectRecord(
          json['seq'] as int,
          RunId(json['runId'] as String),
          HostEffectOp.values.byName(json['op'] as String),
          json['path'] as String,
          Risk.values.byName(json['risk'] as String),
          DateTime.parse(json['at'] as String),
          json['beforeHash'] as String?,
          json['afterHash'] as String?,
        ),
    ];
  }

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) => _transcripts.appendTranscript(runId, message, taints: taints);

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) =>
      _transcripts.transcriptForRun(runId);

  @override
  Future<int> appendCompaction({
    required RunId runId,
    required int fromSeq,
    required int toSeq,
    required String summary,
    required Set<UntrustedSource> taints,
  }) async {
    final seq = await _nextSeq();
    final record = <String, Object?>{
      'v': 1,
      'kind': _compactionKind,
      'seq': seq,
      'runId': runId.value,
      'fromSeq': fromSeq,
      'toSeq': toSeq,
      'summary': summary,
      'taints': [for (final taint in taints) taint.value],
      'at': DateTime.now().toUtc().toIso8601String(),
    };
    // Flushed before the next model record, so a resume reads the same summary
    // the loop used (docs/spec/storage.md, section 15.7).
    await _steps.put(_key(runId, seq), jsonEncode(record));
    await _steps.flush();
    return seq;
  }

  @override
  Future<List<CompactionRecord>> compactionsForRun(RunId runId) async {
    final prefix = '${runId.value}:';
    final result = <CompactionRecord>[];
    for (final key in _steps.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(prefix)) continue;
      final raw = await _steps.get(keyStr);
      if (raw == null) continue;
      final record = _tryCompaction(raw);
      if (record != null) result.add(record);
    }
    result.sort((a, b) => a.seq.compareTo(b.seq));
    return result;
  }

  /// Parses [raw] as a compaction record, or returns `null` for any other
  /// payload so one malformed record cannot break a resume read.
  static CompactionRecord? _tryCompaction(String raw) {
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (json['kind'] != _compactionKind) return null;
      return CompactionRecord(
        RunId(json['runId'] as String),
        json['seq'] as int,
        json['fromSeq'] as int,
        json['toSeq'] as int,
        json['summary'] as String,
        {
          for (final taint in json['taints'] as List<dynamic>)
            UntrustedSource(taint as String),
        },
        DateTime.parse(json['at'] as String),
      );
    } on Object {
      // The payload is on-disk data; a corrupt one must not throw here.
      return null;
    }
  }

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) =>
      _transcripts.putCheckpoint(checkpoint);

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) =>
      _transcripts.checkpointsForRun(runId);

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) =>
      _transcripts.checkpointById(runId, cpId);

  /// The transcript store behind the transcript and checkpoint methods.
  ///
  /// Exposed so the composition root can register a [TranscriptPort] over the
  /// same store the journal uses (ADR-0029).
  HiveTranscriptStore get transcriptStore => _transcripts;
}

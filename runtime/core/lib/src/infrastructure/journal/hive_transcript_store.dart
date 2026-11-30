// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:hive_ce/hive.dart';

import '../../domain/checkpoint.dart';
import '../../domain/ids.dart';
import '../../domain/messages.dart';
import '../../domain/policy.dart';
import '../../domain/ports/transcript_port.dart';
import '../../domain/transcript.dart';

/// Hive-backed implementation of [TranscriptPort]
/// (docs/spec/storage.md, section 15.6; docs/adr/0029-transcript-ownership.md).
///
/// Three stores back the port: a `transcripts` `LazyBox<String>` keyed
/// `{runId}:{seq:012}`, a `checkpoints` `Box<String>` keyed
/// `cp:{runId}:{cpId}`, and an `artifacts` directory addressed by
/// `{sha256}`. Artifacts are immutable and deduplicated by hash; the quota is
/// enforced on write and old data is never deleted to make room. A file larger
/// than the oversize threshold is recorded by hash with the `not restorable`
/// marker instead of being copied.
final class HiveTranscriptStore implements TranscriptPort {
  new _(
    this._transcripts,
    this._checkpoints,
    this._artifactsDir,
    this._quota,
    this._oversizeThresholdBytes,
  );

  /// Default artifact quota: 2 GB (docs/spec/storage.md, section 15.6).
  static const int defaultQuotaBytes = 2 * 1024 * 1024 * 1024;

  /// Default oversize threshold: 10 MB (docs/spec/storage.md, section 15.6).
  static const int defaultOversizeThresholdBytes = 10 * 1024 * 1024;

  /// The transcript entries, keyed `{runId}:{seq:012}`.
  final LazyBox<String> _transcripts;

  /// The checkpoint records, keyed `cp:{runId}:{cpId}`.
  final Box<String> _checkpoints;

  /// The artifact directory, addressed by `{sha256}`.
  final Directory _artifactsDir;

  /// The artifact quota in bytes.
  final int _quota;

  /// The oversize threshold in bytes.
  final int _oversizeThresholdBytes;

  /// Opens (or creates) a transcript store under [directory].
  ///
  /// The `transcripts` and `checkpoints` boxes and the `artifacts`
  /// subdirectory live under [directory]. [quotaBytes] overrides the 2 GB
  /// default; [oversizeThresholdBytes] is recorded for callers that build
  /// checkpoints, and defaults to 10 MB.
  static Future<HiveTranscriptStore> open(
    String directory, {
    int quotaBytes = defaultQuotaBytes,
    int oversizeThresholdBytes = defaultOversizeThresholdBytes,
  }) async {
    Hive.init(directory);
    final transcripts = await Hive.openLazyBox<String>('transcripts');
    final checkpoints = await Hive.openBox<String>('checkpoints');
    final artifactsDir = Directory(
      '${directory.endsWith(Platform.pathSeparator) ? directory.substring(0, directory.length - 1) : directory}${Platform.pathSeparator}artifacts',
    )..createSync(recursive: true);
    return HiveTranscriptStore._(
      transcripts,
      checkpoints,
      artifactsDir,
      quotaBytes,
      oversizeThresholdBytes,
    );
  }

  /// The oversize threshold this store was opened with.
  ///
  /// Exposed so a checkpoint recorder builds `not restorable` markers with the
  /// same threshold the store uses.
  @override
  int get oversizeThresholdBytes => _oversizeThresholdBytes;

  Future<void> close() async {
    await _transcripts.close();
    await _checkpoints.close();
  }

  String _key(RunId runId, int seq) =>
      '${runId.value}:${seq.toString().padLeft(12, '0')}';

  static String _checkpointKey(RunId runId, String cpId) =>
      'cp:${runId.value}:$cpId';

  File _artifactFile(ArtifactRef ref) =>
      File('${_artifactsDir.path}${Platform.pathSeparator}${ref.sha256}');

  /// The next per-run transcript `seq`: one past the highest existing key.
  Future<int> _nextSeq(RunId runId) async {
    final prefix = '${runId.value}:';
    var max = 0;
    for (final key in _transcripts.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(prefix)) continue;
      final seq = int.tryParse(keyStr.substring(prefix.length));
      if (seq != null && seq > max) max = seq;
    }
    return max + 1;
  }

  @override
  Future<int> appendTranscript(
    RunId runId,
    Message message, {
    required Set<UntrustedSource> taints,
  }) async {
    final seq = await _nextSeq(runId);
    final record = <String, Object?>{
      'v': 1,
      'seq': seq,
      'runId': runId.value,
      'role': message.role.name,
      'text': message.text,
      'toolCalls': _toolCallToJson(message.toolCalls),
      'toolResults': _toolResultsToJson(message.toolResults),
      'taints': taints.map((t) => t.value).toList(),
      'at': DateTime.now().toUtc().toIso8601String(),
    };
    await _transcripts.put(_key(runId, seq), jsonEncode(record));
    await _transcripts.flush();
    return seq;
  }

  @override
  Future<List<TranscriptEntry>> transcriptForRun(RunId runId) async {
    final prefix = '${runId.value}:';
    final records = <Map<String, dynamic>>[];
    for (final key in _transcripts.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(prefix)) continue;
      final raw = await _transcripts.get(keyStr);
      if (raw == null) continue;
      records.add(jsonDecode(raw) as Map<String, dynamic>);
    }
    records.sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));
    return [for (final json in records) _entryFromJson(json)];
  }

  @override
  Future<ArtifactRef> putArtifact(List<int> content) async {
    final sha256 = _sha256Hex(content);
    final ref = ArtifactRef(sha256, content.length);
    final file = _artifactFile(ref);
    if (file.existsSync()) {
      return ref;
    }
    final current = _artifactUsage();
    final attempted = current + content.length;
    if (attempted > _quota) {
      throw ArtifactQuotaExceeded(_quota, attempted);
    }
    await file.writeAsBytes(content);
    return ref;
  }

  @override
  Future<List<int>?> readArtifact(ArtifactRef ref) async {
    final file = _artifactFile(ref);
    if (!file.existsSync()) return null;
    return await file.readAsBytes();
  }

  @override
  Future<String> hashContent(List<int> content) async => _sha256Hex(content);

  @override
  Future<void> putCheckpoint(Checkpoint checkpoint) async {
    final record = <String, Object?>{
      'v': 1,
      'runId': checkpoint.runId.value,
      'cpId': checkpoint.cpId,
      'transcriptSeq': checkpoint.transcriptSeq,
      'at': checkpoint.at.toIso8601String(),
      'files': [
        for (final f in checkpoint.files)
          <String, Object?>{
            'path': f.path,
            'sha256': f.sha256,
            'restorable': f.restorable,
            if (!f.restorable) 'marker': CheckpointFile.notRestorableMarker,
          },
      ],
    };
    await _checkpoints.put(
      _checkpointKey(checkpoint.runId, checkpoint.cpId),
      jsonEncode(record),
    );
    await _checkpoints.flush();
  }

  @override
  Future<List<Checkpoint>> checkpointsForRun(RunId runId) async {
    final prefix = 'cp:${runId.value}:';
    final result = <Checkpoint>[];
    for (final key in _checkpoints.keys) {
      final keyStr = key as String;
      if (!keyStr.startsWith(prefix)) continue;
      final raw = _checkpoints.get(keyStr);
      if (raw == null) continue;
      result.add(_checkpointFromJson(jsonDecode(raw) as Map<String, dynamic>));
    }
    result.sort(
      (a, b) => a.at.compareTo(b.at) != 0
          ? a.at.compareTo(b.at)
          : a.cpId.compareTo(b.cpId),
    );
    return result;
  }

  @override
  Future<Checkpoint?> checkpointById(RunId runId, String cpId) async {
    final raw = _checkpoints.get(_checkpointKey(runId, cpId));
    if (raw == null) return null;
    return _checkpointFromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  /// The current total size of the artifacts directory, in bytes.
  int _artifactUsage() {
    var total = 0;
    for (final entity in _artifactsDir.listSync()) {
      if (entity is File) total += entity.lengthSync();
    }
    return total;
  }

  static String _sha256Hex(List<int> content) {
    final digest = _sha256.convert(content);
    return digest.toString();
  }

  static final _sha256 = _Sha256();

  static List<Map<String, Object?>> _toolCallToJson(List<ToolCall> calls) => [
    for (final c in calls)
      <String, Object?>{
        'id': c.id,
        'name': c.name,
        'input': c.input,
        'malformed': c.isMalformed,
        'reason': c.reason,
      },
  ];

  static List<Map<String, Object?>> _toolResultsToJson(
    List<ToolResultBlock> results,
  ) => [
    for (final r in results)
      <String, Object?>{
        'callId': r.callId,
        'value': r.value,
        'error': r.errorCode,
      },
  ];

  static TranscriptEntry _entryFromJson(Map<String, dynamic> json) {
    final role = MessageRole.values.byName(json['role'] as String);
    final text = json['text'] as String;
    final toolCalls = (json['toolCalls'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (c) => c['malformed'] as bool
              ? ToolCall.malformed(
                  id: c['id'] as String,
                  name: c['name'] as String,
                  reason: c['reason'] as String? ?? '',
                )
              : ToolCall.valid(
                  id: c['id'] as String,
                  name: c['name'] as String,
                  input: (c['input'] as Map).cast<String, Object?>(),
                ),
        )
        .toList();
    final toolResults = (json['toolResults'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (r) => (r['error'] as String?) == null
              ? ToolResultBlock.ok(r['callId'] as String, r['value'])
              : ToolResultBlock.error(
                  r['callId'] as String,
                  r['error'] as String,
                ),
        )
        .toList();
    final message = switch (role) {
      MessageRole.system => Message.system(text),
      MessageRole.user => Message.user(text),
      MessageRole.assistant => Message.assistant(text, toolCalls),
      MessageRole.tool => Message(
        MessageRole.tool,
        text,
        const [],
        toolResults,
      ),
    };
    final taints = (json['taints'] as List)
        .cast<String>()
        .map(UntrustedSource.new)
        .toSet();
    return TranscriptEntry(
      RunId(json['runId'] as String),
      json['seq'] as int,
      message,
      taints,
      DateTime.parse(json['at'] as String),
    );
  }

  static Checkpoint _checkpointFromJson(Map<String, dynamic> json) {
    final files = (json['files'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (f) => CheckpointFile(
            f['path'] as String,
            f['sha256'] as String,
            f['restorable'] as bool,
          ),
        )
        .toList();
    return Checkpoint(
      RunId(json['runId'] as String),
      json['cpId'] as String,
      files,
      json['transcriptSeq'] as int,
      DateTime.parse(json['at'] as String),
    );
  }
}

/// Minimal SHA-256 wrapper so the store does not pull a crypto dependency into
/// the core's public surface.
final class _Sha256 {
  static final List<int> _k = _buildConstants();

  List<int> convert(List<int> input) {
    final bytes = Uint8List.fromList(input);
    final padded = _pad(bytes);
    final h = _initialHash();
    for (var chunk = 0; chunk < padded.length; chunk += 64) {
      _processChunk(h, padded, chunk);
    }
    final result = <int>[];
    for (final word in h) {
      for (var shift = 24; shift >= 0; shift -= 8) {
        result.add((word >> shift) & 0xFF);
      }
    }
    return result;
  }

  Uint8List _pad(Uint8List bytes) {
    final bitLength = bytes.length * 8;
    final withOne = Uint8List(bytes.length + 1);
    withOne.setRange(0, bytes.length, bytes);
    withOne[bytes.length] = 0x80;
    final paddedLength = ((withOne.length + 8 + 63) ~/ 64) * 64;
    final padded = Uint8List(paddedLength);
    padded.setRange(0, withOne.length, withOne);
    final lengthBytes = _toBigEndian64(bitLength);
    padded.setRange(padded.length - 8, padded.length, lengthBytes);
    return padded;
  }

  Uint8List _toBigEndian64(int value) {
    final out = Uint8List(8);
    for (var i = 7; i >= 0; i--) {
      out[i] = value & 0xFF;
      value = value >> 8;
    }
    return out;
  }

  List<int> _initialHash() => <int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ];

  void _processChunk(List<int> h, Uint8List data, int offset) {
    final w = List<int>.filled(64, 0);
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      w[i] =
          ((data[j] << 24) |
              (data[j + 1] << 16) |
              (data[j + 2] << 8) |
              data[j + 3]) &
          0xFFFFFFFF;
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
    }
    var a = h[0];
    var b = h[1];
    var c = h[2];
    var d = h[3];
    var e = h[4];
    var f = h[5];
    var g = h[6];
    var hh = h[7];
    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ (~e & g);
      final temp1 = (hh + s1 + ch + _k[i] + w[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xFFFFFFFF;
      hh = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xFFFFFFFF;
    }
    h[0] = (h[0] + a) & 0xFFFFFFFF;
    h[1] = (h[1] + b) & 0xFFFFFFFF;
    h[2] = (h[2] + c) & 0xFFFFFFFF;
    h[3] = (h[3] + d) & 0xFFFFFFFF;
    h[4] = (h[4] + e) & 0xFFFFFFFF;
    h[5] = (h[5] + f) & 0xFFFFFFFF;
    h[6] = (h[6] + g) & 0xFFFFFFFF;
    h[7] = (h[7] + hh) & 0xFFFFFFFF;
  }

  static int _rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xFFFFFFFF;

  static List<int> _buildConstants() {
    // The SHA-256 round constants (first 32 bits of the fractional parts of
    // the cube roots of the first 64 primes).
    return const <int>[
      0x428a2f98,
      0x71374491,
      0xb5c0fbcf,
      0xe9b5dba5,
      0x3956c25b,
      0x59f111f1,
      0x923f82a4,
      0xab1c5ed5,
      0xd807aa98,
      0x12835b01,
      0x243185be,
      0x550c7dc3,
      0x72be5d74,
      0x80deb1fe,
      0x9bdc06a7,
      0xc19bf174,
      0xe49b69c1,
      0xefbe4786,
      0x0fc19dc6,
      0x240ca1cc,
      0x2de92c6f,
      0x4a7484aa,
      0x5cb0a9dc,
      0x76f988da,
      0x983e5152,
      0xa831c66d,
      0xb00327c8,
      0xbf597fc7,
      0xc6e00bf3,
      0xd5a79147,
      0x06ca6351,
      0x14292967,
      0x27b70a85,
      0x2e1b2138,
      0x4d2c6dfc,
      0x53380d13,
      0x650a7354,
      0x766a0abb,
      0x81c2c92e,
      0x92722c85,
      0xa2bfe8a1,
      0xa81a664b,
      0xc24b8b70,
      0xc76c51a3,
      0xd192e819,
      0xd6990624,
      0xf40e3585,
      0x106aa070,
      0x19a4c116,
      0x1e376c08,
      0x2748774c,
      0x34b0bcb5,
      0x391c0cb3,
      0x4ed8aa4a,
      0x5b9cca4f,
      0x682e6ff3,
      0x748f82ee,
      0x78a5636f,
      0x84c87814,
      0x8cc70208,
      0x90befffa,
      0xa4506ceb,
      0xbef9a3f7,
      0xc67178f2,
    ];
  }
}

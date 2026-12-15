// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Interim client-side response models for the `/v1` REST resources
/// (docs/spec/api.md, section 16.3).
///
/// These mirror the JSON field names the server uses today
/// (`runtime/core/lib/src/infrastructure/server/routes.dart`):
/// `RunView{id,profile,state,session_id,result,created_at,steps}`,
/// `ApprovalRequestView{id,run_id,tool,input,deadline}`,
/// `ApprovalDecisionView{id,approved}`, `TranscriptView{run_id,entries}`,
/// and `ExtensionView{id,state}`.
///
/// Seam: docs/spec/contracts.md (section 10.3) lists `Run`,
/// `ApprovalRequest`, `ApprovalDecision`, and `ExtensionManifest` as planned
/// schemantic DTOs in `packages/contracts`. When those land, replace these
/// classes with the contract types and keep the JSON field names stable so the
/// wire format does not change. The client depends only on `contracts` and
/// `http` (docs/spec/architecture.md, section 6), never on `runtime/core`.
library;

/// A run as the REST resources report it (docs/spec/api.md, section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic `Run` contract. [state] is the run-state name (for example
/// `running` or `completed`); the client keeps it as a string so it does not
/// depend on the core `RunState` enum.
final class RunView {
  /// Creates a run view.
  const new({
    required this.id,
    required this.profile,
    required this.state,
    required this.createdAt,
    this.sessionId,
    this.result,
    this.steps = 0,
    this.changedFiles = const <String>[],
  });

  /// The run identifier.
  final String id;

  /// The profile the run executes.
  final String profile;

  /// The run-state name.
  final String state;

  /// When the run was created.
  final DateTime createdAt;

  /// The session the run belongs to, if any.
  final String? sessionId;

  /// The final reply text when the run completed, else `null`.
  final String? result;

  /// Journal steps completed so far.
  final int steps;

  /// The files the run changed, built from the journal's host-effect records
  /// (docs/spec/task-mode.md, section 29.2), not from the model's words.
  final List<String> changedFiles;

  /// Decodes a run view from its JSON object.
  factory fromJson(Map<String, Object?> json) => RunView(
    id: json['id']! as String,
    profile: json['profile']! as String,
    state: json['state']! as String,
    createdAt: DateTime.parse(json['created_at']! as String),
    sessionId: json['session_id'] as String?,
    result: json['result'] as String?,
    steps: (json['steps'] as num?)?.toInt() ?? 0,
    changedFiles:
        (json['changed_files'] as List?)?.cast<String>() ?? const <String>[],
  );

  /// Encodes the run view; mirrors [RunView.fromJson].
  Map<String, Object?> toJson() => {
    'id': id,
    'profile': profile,
    'state': state,
    'session_id': sessionId,
    'result': result,
    'created_at': createdAt.toIso8601String(),
    'steps': steps,
    'changed_files': changedFiles,
  };
}

/// A tool call waiting for the owner's decision (docs/spec/api.md,
/// section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic `ApprovalRequest` contract.
final class ApprovalRequestView {
  /// Creates a pending-approval view.
  const new({
    required this.id,
    required this.runId,
    required this.tool,
    this.input,
    required this.deadline,
  });

  /// The approval identifier.
  final String id;

  /// The run that requested the approval.
  final String runId;

  /// The LLM name of the tool that wants to run.
  final String tool;

  /// The decoded JSON tool arguments, or `null` when the daemon withheld
  /// them (the caller's token lacks `read.io`) or the field is absent.
  final Object? input;

  /// When the approval expires.
  final DateTime deadline;

  /// Decodes a pending-approval view from its JSON object.
  factory fromJson(Map<String, Object?> json) => ApprovalRequestView(
    id: json['id']! as String,
    runId: json['run_id']! as String,
    tool: json['tool']! as String,
    input: json['input'],
    deadline: DateTime.parse(json['deadline']! as String),
  );

  /// Encodes the view; mirrors [ApprovalRequestView.fromJson].
  Map<String, Object?> toJson() => {
    'id': id,
    'run_id': runId,
    'tool': tool,
    'input': input,
    'deadline': deadline.toIso8601String(),
  };
}

/// The outcome of a decision on an approval (docs/spec/api.md, section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic `ApprovalDecision` contract.
final class ApprovalDecisionView {
  /// Creates a decision view.
  const new({required this.id, required this.approved});

  /// The approval that was decided.
  final String id;

  /// Whether the action may run.
  final bool approved;

  /// Decodes a decision view from its JSON object.
  factory fromJson(Map<String, Object?> json) => ApprovalDecisionView(
    id: json['id']! as String,
    approved: json['approved']! as bool,
  );

  /// Encodes the view; mirrors [ApprovalDecisionView.fromJson].
  Map<String, Object?> toJson() => {'id': id, 'approved': approved};
}

/// One file recorded in a checkpoint as `GET /v1/runs/{id}/checkpoints`
/// reports it (docs/spec/api.md, section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic contracts. [restorable] is `false` for a file that was too large
/// to copy; [marker] then carries the `not restorable` note the owner sees.
final class CheckpointFileView {
  /// Creates a checkpoint file view.
  const new({
    required this.path,
    required this.sha256,
    required this.restorable,
    this.marker,
  });

  /// The file path, normalized against the workspace root.
  final String path;

  /// The lowercase-hex SHA-256 of the file content.
  final String sha256;

  /// Whether the file content was stored and can be restored.
  final bool restorable;

  /// The `not restorable` marker, present only when [restorable] is `false`.
  final String? marker;

  /// Decodes a checkpoint file view from its JSON object.
  factory fromJson(Map<String, Object?> json) => CheckpointFileView(
    path: json['path']! as String,
    sha256: json['sha256']! as String,
    restorable: json['restorable']! as bool,
    marker: json['marker'] as String?,
  );

  /// Encodes the view; mirrors [CheckpointFileView.fromJson].
  Map<String, Object?> toJson() => {
    'path': path,
    'sha256': sha256,
    'restorable': restorable,
    if (marker != null) 'marker': marker,
  };
}

/// A checkpoint as `GET /v1/runs/{id}/checkpoints` reports it
/// (docs/spec/api.md, section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic contracts.
final class CheckpointView {
  /// Creates a checkpoint view.
  const new({
    required this.cpId,
    required this.files,
    required this.transcriptSeq,
    required this.at,
  });

  /// The checkpoint identifier, unique within the run.
  final String cpId;

  /// The files captured, in a stable order.
  final List<CheckpointFileView> files;

  /// The transcript position at the time of the checkpoint.
  final int transcriptSeq;

  /// When the checkpoint was created.
  final DateTime at;

  /// Decodes a checkpoint view from its JSON object.
  factory fromJson(Map<String, Object?> json) => CheckpointView(
    cpId: json['cp_id']! as String,
    files: (json['files']! as List)
        .map(
          (Object? item) =>
              CheckpointFileView.fromJson(item! as Map<String, Object?>),
        )
        .toList(),
    transcriptSeq: (json['transcript_seq'] as num?)?.toInt() ?? 0,
    at: DateTime.parse(json['at']! as String),
  );

  /// Encodes the view; mirrors [CheckpointView.fromJson].
  Map<String, Object?> toJson() => {
    'cp_id': cpId,
    'files': files.map((f) => f.toJson()).toList(),
    'transcript_seq': transcriptSeq,
    'at': at.toIso8601String(),
  };
}

/// A tool call attached to an assistant transcript entry
/// (docs/spec/api.md, section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic contracts. [input] is the decoded JSON arguments the model sent;
/// [malformed] marks a call whose arguments did not parse, in which case
/// [reason] explains why.
final class ToolCallView {
  /// Creates a tool call view.
  const new({
    required this.id,
    required this.name,
    required this.input,
    required this.malformed,
    this.reason,
  });

  /// The call identifier the matching tool result refers to.
  final String id;

  /// The tool name.
  final String name;

  /// The decoded JSON arguments, or `null` when none were sent.
  final Object? input;

  /// Whether the arguments failed to parse.
  final bool malformed;

  /// Why the arguments are malformed, when [malformed] is `true`.
  final String? reason;

  /// Decodes a tool call from its JSON object.
  factory fromJson(Map<String, Object?> json) => ToolCallView(
    id: json['id']! as String,
    name: json['name']! as String,
    input: json['input'],
    malformed: json['malformed']! as bool,
    reason: json['reason'] as String?,
  );

  /// Encodes the view; mirrors [ToolCallView.fromJson].
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'input': input,
    'malformed': malformed,
    'reason': reason,
  };
}

/// A tool result attached to a `tool` transcript entry
/// (docs/spec/api.md, section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic contracts. [value] is the decoded JSON result and [error] is the
/// error code when the call failed.
final class ToolResultView {
  /// Creates a tool result view.
  const new({required this.callId, required this.value, this.error});

  /// The tool call this result answers.
  final String callId;

  /// The decoded JSON result, or `null` when the call failed.
  final Object? value;

  /// The error code when the call failed, else `null`.
  final String? error;

  /// Decodes a tool result from its JSON object.
  factory fromJson(Map<String, Object?> json) => ToolResultView(
    callId: json['call_id']! as String,
    value: json['value'],
    error: json['error'] as String?,
  );

  /// Encodes the view; mirrors [ToolResultView.fromJson].
  Map<String, Object?> toJson() => {
    'call_id': callId,
    'value': value,
    'error': error,
  };
}

/// One entry of a run's transcript as `GET /v1/runs/{id}/transcript` reports it
/// (docs/spec/api.md, section 16.3; docs/spec/storage.md, section 15.6).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic contracts. [role] is the message role name (`system`, `user`,
/// `assistant`, or `tool`).
final class TranscriptEntryView {
  /// Creates a transcript entry view.
  const new({
    required this.seq,
    required this.role,
    required this.text,
    required this.at,
    this.toolCalls = const <ToolCallView>[],
    this.toolResults = const <ToolResultView>[],
    this.taints = const <String>[],
  });

  /// The entry's position in the run.
  final int seq;

  /// The message role name.
  final String role;

  /// The message text.
  final String text;

  /// When the entry was recorded.
  final DateTime at;

  /// The tool calls attached to an assistant message.
  final List<ToolCallView> toolCalls;

  /// The tool results attached to a `tool` message.
  final List<ToolResultView> toolResults;

  /// The untrusted-source labels active when the entry was appended.
  final List<String> taints;

  /// Decodes a transcript entry from its JSON object.
  factory fromJson(Map<String, Object?> json) => TranscriptEntryView(
    seq: (json['seq'] as num?)?.toInt() ?? 0,
    role: json['role']! as String,
    text: json['text']! as String,
    at: DateTime.parse(json['at']! as String),
    toolCalls:
        (json['tool_calls'] as List?)
            ?.map(
              (Object? item) =>
                  ToolCallView.fromJson(item! as Map<String, Object?>),
            )
            .toList() ??
        const <ToolCallView>[],
    toolResults:
        (json['tool_results'] as List?)
            ?.map(
              (Object? item) =>
                  ToolResultView.fromJson(item! as Map<String, Object?>),
            )
            .toList() ??
        const <ToolResultView>[],
    taints: (json['taints'] as List?)?.cast<String>() ?? const <String>[],
  );

  /// Encodes the view; mirrors [TranscriptEntryView.fromJson].
  Map<String, Object?> toJson() => {
    'seq': seq,
    'role': role,
    'text': text,
    'tool_calls': toolCalls.map((call) => call.toJson()).toList(),
    'tool_results': toolResults.map((result) => result.toJson()).toList(),
    'taints': taints,
    'at': at.toIso8601String(),
  };
}

/// A run's transcript as `GET /v1/runs/{id}/transcript` reports it
/// (docs/spec/api.md, section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic contracts. [entries] are in `seq` order.
final class TranscriptView {
  /// Creates a transcript view.
  const new({required this.runId, required this.entries});

  /// The run the transcript belongs to.
  final String runId;

  /// The transcript entries, in `seq` order.
  final List<TranscriptEntryView> entries;

  /// Decodes a transcript from its JSON object.
  factory fromJson(Map<String, Object?> json) => TranscriptView(
    runId: json['run_id']! as String,
    entries: (json['entries']! as List)
        .map(
          (Object? item) =>
              TranscriptEntryView.fromJson(item! as Map<String, Object?>),
        )
        .toList(),
  );

  /// Encodes the view; mirrors [TranscriptView.fromJson].
  Map<String, Object?> toJson() => {
    'run_id': runId,
    'entries': entries.map((entry) => entry.toJson()).toList(),
  };
}

/// A loaded extension as `GET /v1/extensions` reports it (docs/spec/api.md,
/// section 16.3).
///
/// Interim wire model; see the library documentation for the seam to the
/// schemantic `ExtensionManifest` contract. [state] is the extension lifecycle
/// name (`loaded`, `draining`, `crashed`, `stopped`).
final class ExtensionView {
  /// Creates an extension view.
  const new({required this.id, required this.state});

  /// The extension identifier from its manifest.
  final String id;

  /// The lifecycle state name.
  final String state;

  /// Decodes an extension view from its JSON object.
  factory fromJson(Map<String, Object?> json) =>
      ExtensionView(id: json['id']! as String, state: json['state']! as String);

  /// Encodes the view; mirrors [ExtensionView.fromJson].
  Map<String, Object?> toJson() => {'id': id, 'state': state};
}

/// One `alterione doctor` check result as `GET /v1/doctor` reports it
/// (docs/spec/clients-cli.md, section 19).
///
/// Interim wire model, mirroring the core `DoctorCheck`. [status] is one of
/// `ok`, `warn`, `fail`, or `skipped`; the CLI keeps it as a string so it does
/// not depend on a core enum.
final class DoctorCheckView {
  /// Creates a doctor check view.
  const new({required this.name, required this.status, required this.detail});

  /// The check identifier, for example `daemon` or `llama_tools`.
  final String name;

  /// The outcome: `ok`, `warn`, `fail`, or `skipped`.
  final String status;

  /// A human-readable explanation, secret-free.
  final String detail;

  /// Decodes a doctor check from its JSON object.
  factory fromJson(Map<String, Object?> json) => DoctorCheckView(
    name: json['name']! as String,
    status: json['status']! as String,
    detail: json['detail']! as String,
  );

  /// Encodes the check; mirrors [DoctorCheckView.fromJson].
  Map<String, Object?> toJson() => {
    'name': name,
    'status': status,
    'detail': detail,
  };
}

/// The `alterione doctor` report as `GET /v1/doctor` returns it
/// (docs/spec/clients-cli.md, section 19).
///
/// Interim wire model, mirroring the core `DoctorReport`: the ordered [checks]
/// and the [scopes] the caller's token grants.
final class DoctorReportView {
  /// Creates a doctor report view.
  const new({required this.checks, required this.scopes});

  /// The checks, in the order the CLI renders them.
  final List<DoctorCheckView> checks;

  /// The wire names of the scopes the caller's token grants.
  final List<String> scopes;

  /// Decodes a doctor report from its JSON object.
  factory fromJson(Map<String, Object?> json) => DoctorReportView(
    checks: (json['checks']! as List)
        .map(
          (Object? item) =>
              DoctorCheckView.fromJson(item! as Map<String, Object?>),
        )
        .toList(),
    scopes: (json['scopes']! as List).cast<String>(),
  );

  /// Encodes the report; mirrors [DoctorReportView.fromJson].
  Map<String, Object?> toJson() => {
    'checks': checks.map((check) => check.toJson()).toList(),
    'scopes': scopes,
  };
}

/// A trigger as `GET /v1/triggers` reports it (docs/spec/api.md, section 16.3;
/// M9 Step 6).
///
/// Interim wire model; see the library documentation for the seam to a
/// schemantic trigger contract. [lastFired] and [nextFire] are `null` when the
/// trigger has never fired or is not scheduled (for example a webhook trigger).
final class TriggerView {
  /// Creates a trigger view.
  const new({
    required this.id,
    required this.profile,
    required this.enabled,
    this.lastFired,
    this.nextFire,
  });

  /// The trigger identifier.
  final String id;

  /// The profile the trigger starts a run in.
  final String profile;

  /// Whether the trigger is enabled.
  final bool enabled;

  /// When the trigger last fired, or `null` if it never did.
  final DateTime? lastFired;

  /// When the trigger is next scheduled to fire, or `null` when it is not
  /// scheduled.
  final DateTime? nextFire;

  /// Decodes a trigger view from its JSON object.
  factory fromJson(Map<String, Object?> json) => TriggerView(
    id: json['id']! as String,
    profile: json['profile']! as String,
    enabled: json['enabled']! as bool,
    lastFired: json['last_fired'] == null
        ? null
        : DateTime.parse(json['last_fired']! as String),
    nextFire: json['next_fire'] == null
        ? null
        : DateTime.parse(json['next_fire']! as String),
  );

  /// Encodes the view; mirrors [TriggerView.fromJson].
  Map<String, Object?> toJson() => {
    'id': id,
    'profile': profile,
    'enabled': enabled,
    'last_fired': lastFired?.toUtc().toIso8601String(),
    'next_fire': nextFire?.toUtc().toIso8601String(),
  };
}

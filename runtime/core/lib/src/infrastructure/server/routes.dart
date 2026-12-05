// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Wire DTOs and resource ports for the `/v1` REST resources
/// (docs/spec/api.md, section 16.3).
///
/// The routes in `HttpApi` do not depend on the concrete application services
/// (`RunService`, `ApprovalsBloc`, `StatePublisher`) directly: those have no
/// run registry or query/mutation surface yet, and the daemon composition that
/// adapts them is M4 Step 9. Instead the routes depend on the narrow
/// [RunResourcePort], [ApprovalResourcePort], and [ExtensionResourcePort]
/// seams below; the daemon supplies adapters over the real services, and tests
/// supply fakes. This keeps `infrastructure/server` free of any application
/// type it does not need and makes each route testable in isolation.
library;

import '../../domain/checkpoint.dart';
import '../../domain/ids.dart';
import '../../domain/run.dart';
import '../../domain/run_state.dart';
import '../../domain/transcript.dart';

/// What a client sends to `POST /v1/runs`: the profile, the input, and an
/// optional session id (docs/spec/api.md, section 16.3).
///
/// Interim wire DTO. docs/spec/contracts.md (section 10.3) lists
/// `RunCreateRequest` as a planned schemantic DTO in `packages/contracts`, but
/// it does not exist yet. Per the M4 Step 4 precedent (`PairRequest`), this
/// local shape is a seam: replace it with the schemantic `RunCreateRequest`
/// when that contract lands, and keep the JSON field names `profile`, `input`,
/// and `session_id` stable so the wire format does not change.
final class RunCreateRequest {
  /// Creates a request for [profile] with [input] and an optional [sessionId].
  ///
  /// [mode] defaults to `null`, which the registry reads as `RunMode.task` so
  /// the existing `POST /v1/runs` behaviour is unchanged; a triggered run sets
  /// it to the trigger profile's mode (docs/spikes/m9-triggers-services.md,
  /// decision 3).
  const new({
    required this.profile,
    required this.input,
    this.sessionId,
    this.mode,
  });

  /// The profile the run executes.
  final String profile;

  /// The run input (the initial prompt).
  final String input;

  /// The session the run belongs to, if any.
  final String? sessionId;

  /// The mode the run executes in, or `null` for the default `task`.
  final RunMode? mode;

  /// Decodes a request body, or returns `null` when [body] is not a JSON object
  /// with non-empty string `profile` and `input` (a 400 in the route).
  static RunCreateRequest? fromJson(Object? body) {
    if (body is! Map<String, Object?>) return null;
    final profile = body['profile'];
    final input = body['input'];
    if (profile is! String || profile.isEmpty) return null;
    if (input is! String || input.isEmpty) return null;
    final sessionId = body['session_id'];
    if (sessionId != null && sessionId is! String) return null;
    final mode = body['mode'];
    if (mode != null && mode is! String) return null;
    RunMode? parsedMode;
    if (mode != null) {
      try {
        parsedMode = RunMode.values.byName(mode as String);
      } on ArgumentError {
        return null;
      }
    }
    return RunCreateRequest(
      profile: profile,
      input: input,
      sessionId: sessionId as String?,
      mode: parsedMode,
    );
  }
}

/// A run as the REST resources report it (docs/spec/api.md, section 16.3).
///
/// Interim wire DTO, same seam as [RunCreateRequest]: replace with the
/// schemantic `Run` from `packages/contracts` when it is added. The JSON field
/// names `id`, `profile`, `state`, `session_id`, `result`, `created_at`, and
/// `steps` are the intended contract; `steps` is the journal step count that
/// `GET /v1/runs/{id}` adds (section 16.3). Every key is always present so the
/// shape is stable for golden tests.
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
    this.changedFiles = const [],
  });

  /// The run identifier.
  final String id;

  /// The profile the run executes.
  final String profile;

  /// The run's current state.
  final RunState state;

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

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {
    'id': id,
    'profile': profile,
    'state': state.name,
    'session_id': sessionId,
    'result': result,
    'created_at': createdAt.toIso8601String(),
    'steps': steps,
    'changed_files': changedFiles,
  };
}

/// One entry of a run's transcript as `GET /v1/runs/{id}/transcript` reports
/// it (docs/spec/api.md, section 16.3; docs/spec/storage.md, section 15.6).
///
/// Interim wire DTO, same seam as [RunCreateRequest]. The JSON field names
/// `seq`, `role`, `text`, `tool_calls`, `tool_results`, `taints`, and `at` are
/// the intended contract; every key is always present so the shape is stable
/// for golden tests. The entry mirrors one [TranscriptEntry] written by the
/// recorder (ADR-0029).
final class TranscriptEntryView {
  /// Creates a transcript entry view.
  const new({
    required this.seq,
    required this.role,
    required this.text,
    required this.toolCalls,
    required this.toolResults,
    required this.taints,
    required this.at,
  });

  /// Builds a view from a stored [entry].
  factory fromEntry(TranscriptEntry entry) {
    final message = entry.message;
    return TranscriptEntryView(
      seq: entry.seq,
      role: message.role.name,
      text: message.text,
      toolCalls: [
        for (final call in message.toolCalls)
          <String, Object?>{
            'id': call.id,
            'name': call.name,
            'input': call.input,
            'malformed': call.isMalformed,
            'reason': call.reason,
          },
      ],
      toolResults: [
        for (final result in message.toolResults)
          <String, Object?>{
            'call_id': result.callId,
            'value': result.value,
            'error': result.errorCode,
          },
      ],
      taints: entry.taints.map((t) => t.value).toList(),
      at: entry.at.toIso8601String(),
    );
  }

  /// The entry's position in the run.
  final int seq;

  /// The message role name (`system`, `user`, `assistant`, `tool`).
  final String role;

  /// The message text.
  final String text;

  /// The tool calls attached to an assistant message.
  final List<Map<String, Object?>> toolCalls;

  /// The tool results attached to a `tool` message.
  final List<Map<String, Object?>> toolResults;

  /// The untrusted-source labels active when the entry was appended.
  final List<String> taints;

  /// When the entry was recorded.
  final String at;

  /// The JSON object for this entry.
  Map<String, Object?> toJson() => {
    'seq': seq,
    'role': role,
    'text': text,
    'tool_calls': toolCalls,
    'tool_results': toolResults,
    'taints': taints,
    'at': at,
  };
}

/// A run's transcript as `GET /v1/runs/{id}/transcript` reports it
/// (docs/spec/api.md, section 16.3).
///
/// Interim wire DTO, same seam as [RunCreateRequest]. The JSON field names
/// `run_id` and `entries` are the intended contract; every key is always
/// present so the shape is stable for golden tests.
final class TranscriptView {
  /// Creates a transcript view.
  const new({required this.runId, required this.entries});

  /// Builds a view from [runId] and its stored [entries], in `seq` order.
  factory fromEntries(RunId runId, List<TranscriptEntry> entries) =>
      TranscriptView(
        runId: runId.value,
        entries: [
          for (final entry in entries) TranscriptEntryView.fromEntry(entry),
        ],
      );

  /// The run the transcript belongs to.
  final String runId;

  /// The transcript entries, in `seq` order.
  final List<TranscriptEntryView> entries;

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {
    'run_id': runId,
    'entries': entries.map((e) => e.toJson()).toList(),
  };
}

/// One file recorded in a checkpoint as `GET /v1/runs/{id}/checkpoints`
/// reports it (docs/spec/api.md, section 16.3; docs/spec/storage.md,
/// section 15.6).
///
/// Interim wire DTO, same seam as [RunCreateRequest]. The JSON field names
/// `path`, `sha256`, and `restorable` are the intended contract; every key is
/// always present so the shape is stable for golden tests. A file that was too
/// large to copy carries `restorable: false` and the `not restorable` marker
/// the owner sees (section 15.6).
final class CheckpointFileView {
  /// Creates a checkpoint file view.
  const new({
    required this.path,
    required this.sha256,
    required this.restorable,
  });

  /// Builds a view from a stored [CheckpointFile].
  factory fromFile(CheckpointFile file) => CheckpointFileView(
    path: file.path,
    sha256: file.sha256,
    restorable: file.restorable,
  );

  /// The file path, normalized against the workspace root.
  final String path;

  /// The lowercase-hex SHA-256 of the file content.
  final String sha256;

  /// Whether the file content was stored and can be restored.
  final bool restorable;

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {
    'path': path,
    'sha256': sha256,
    'restorable': restorable,
    if (!restorable) 'marker': CheckpointFile.notRestorableMarker,
  };
}

/// A checkpoint as `GET /v1/runs/{id}/checkpoints` reports it
/// (docs/spec/api.md, section 16.3).
///
/// Interim wire DTO, same seam as [RunCreateRequest]. The JSON field names
/// `cp_id`, `files`, `transcript_seq`, and `at` are the intended contract;
/// every key is always present so the shape is stable for golden tests.
final class CheckpointView {
  /// Creates a checkpoint view.
  const new({
    required this.cpId,
    required this.files,
    required this.transcriptSeq,
    required this.at,
  });

  /// Builds a view from a stored [Checkpoint].
  factory fromCheckpoint(Checkpoint checkpoint) => CheckpointView(
    cpId: checkpoint.cpId,
    files: [
      for (final file in checkpoint.files) CheckpointFileView.fromFile(file),
    ],
    transcriptSeq: checkpoint.transcriptSeq,
    at: checkpoint.at,
  );

  /// The checkpoint identifier, unique within the run.
  final String cpId;

  /// The files captured, in a stable order.
  final List<CheckpointFileView> files;

  /// The transcript position at the time of the checkpoint.
  final int transcriptSeq;

  /// When the checkpoint was created.
  final DateTime at;

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {
    'cp_id': cpId,
    'files': files.map((f) => f.toJson()).toList(),
    'transcript_seq': transcriptSeq,
    'at': at.toIso8601String(),
  };
}

/// A tool call waiting for the owner's decision (docs/spec/api.md,
/// section 16.3).
///
/// Interim wire DTO, same seam as [RunCreateRequest]: replace with the
/// schemantic `ApprovalRequest` from `packages/contracts` when it is added. The
/// JSON field names `id`, `run_id`, `tool`, and `deadline` are the intended
/// contract.
final class ApprovalRequestView {
  /// Creates a pending-approval view.
  const new({
    required this.id,
    required this.runId,
    required this.tool,
    required this.deadline,
  });

  /// The approval identifier.
  final String id;

  /// The run that requested the approval.
  final String runId;

  /// The LLM name of the tool that wants to run.
  final String tool;

  /// When the approval expires.
  final DateTime deadline;

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {
    'id': id,
    'run_id': runId,
    'tool': tool,
    'deadline': deadline.toIso8601String(),
  };
}

/// The outcome of a decision on an approval (docs/spec/api.md, section 16.3).
///
/// Interim wire DTO, same seam as [RunCreateRequest]: replace with the
/// schemantic `ApprovalDecision` from `packages/contracts` when it is added.
/// The JSON field names `id` and `approved` are the intended contract.
final class ApprovalDecisionView {
  /// Creates a decision view.
  const new({required this.id, required this.approved});

  /// The approval that was decided.
  final String id;

  /// Whether the action may run.
  final bool approved;

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {'id': id, 'approved': approved};
}

/// A loaded extension as `GET /v1/extensions` reports it (docs/spec/api.md,
/// section 16.3).
///
/// Interim wire DTO, same seam as [RunCreateRequest]: replace with the
/// schemantic `ExtensionManifest` from `packages/contracts` when it is added.
/// The JSON field names `id` and `state` are the intended contract; `state` is
/// the extension lifecycle name (`loaded`, `draining`, `crashed`, `stopped`).
final class ExtensionView {
  /// Creates an extension view.
  const new({required this.id, required this.state});

  /// The extension identifier from its manifest.
  final String id;

  /// The lifecycle state name.
  final String state;

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {'id': id, 'state': state};
}

/// The outcome of a run lifecycle action (`:cancel`, `:pause`, `:resume`).
sealed class RunActionResult {
  const new();
}

/// The action applied; [view] is the run in its new state.
final class RunActionApplied extends RunActionResult {
  /// Creates an applied result for [view].
  const new(this.view);

  /// The run in its new state.
  final RunView view;
}

/// The run id is unknown (a 404 in the route).
final class RunActionNotFound extends RunActionResult {
  /// Creates a not-found result.
  const new();
}

/// The transition is not valid from the run's current state (a 409 in the
/// route).
final class RunActionConflict extends RunActionResult {
  /// Creates a conflict result describing [message].
  const new(this.message);

  /// A human-readable reason, secret-free.
  final String message;
}

/// The resource seam behind the `/v1/runs` routes (docs/spec/api.md,
/// section 16.3).
///
/// The daemon (M4 Step 9) implements this over `RunService` and the run
/// registry; tests implement it as a fake. Each method maps to one route, and
/// the route owns authentication and scope enforcement before calling in.
abstract interface class RunResourcePort {
  /// Starts a run from [request] and returns its view.
  Future<RunView> createRun(RunCreateRequest request);

  /// Lists runs, optionally filtered by [state] and capped at [limit].
  Future<List<RunView>> listRuns({RunState? state, int? limit});

  /// Returns the run [id], or `null` when it is unknown.
  Future<RunView?> getRun(String id);

  /// Returns the transcript of run [id], or `null` when the run is unknown.
  ///
  /// The transcript is the run's messages, assistant turns, and tool results in
  /// `seq` order (docs/spec/storage.md, section 15.6). The route exposes it
  /// under the `read.io` scope (section 16.3).
  Future<TranscriptView?> getTranscript(String id);

  /// Returns the checkpoints of run [id], oldest first.
  ///
  /// An unknown run id yields an empty list (the route is a 404 when the run is
  /// unknown, so the port returns `null` for that case). The route exposes the
  /// list under the `read` scope (section 16.3).
  Future<List<CheckpointView>?> getCheckpoints(String id);

  /// Restores the checkpoint [checkpointId] of run [id]
  /// (docs/spec/task-mode.md, section 29.2).
  ///
  /// The owner performs the rollback; the route requires confirmation and the
  /// `run` scope. Returns [RunActionNotFound] when the run or the checkpoint is
  /// unknown, and [RunActionConflict] when the checkpoint cannot be restored
  /// (for example it contains a file that was not copied).
  Future<RunActionResult> restoreRun(String id, String checkpointId);

  /// Cancels the run [id].
  Future<RunActionResult> cancelRun(String id);

  /// Pauses the run [id].
  Future<RunActionResult> pauseRun(String id);

  /// Resumes the run [id].
  Future<RunActionResult> resumeRun(String id);
}

/// The outcome of a decision on an approval.
sealed class ApprovalDecisionResult {
  const new();
}

/// The decision was applied; [view] is the recorded decision.
final class ApprovalDecided extends ApprovalDecisionResult {
  /// Creates a decided result for [view].
  const new(this.view);

  /// The recorded decision.
  final ApprovalDecisionView view;
}

/// The approval id is unknown (a 404 in the route).
final class ApprovalNotFound extends ApprovalDecisionResult {
  /// Creates a not-found result.
  const new();
}

/// A decision was already made for the approval; the first answer wins (a 409
/// in the route, docs/spec/api.md, section 16.3).
final class ApprovalConflict extends ApprovalDecisionResult {
  /// Creates a conflict result.
  const new();
}

/// The resource seam behind the `/v1/approvals` routes (docs/spec/api.md,
/// section 16.3).
///
/// The daemon (M4 Step 9) implements this over `ApprovalsBloc`; tests
/// implement it as a fake. [decideApproval] enforces the first-answer-wins
/// rule: a second decision for the same id is an [ApprovalConflict].
abstract interface class ApprovalResourcePort {
  /// Lists the approvals still waiting for a decision.
  Future<List<ApprovalRequestView>> pendingApprovals();

  /// Records the owner's [approved] decision for [id].
  Future<ApprovalDecisionResult> decideApproval(String id, bool approved);
}

/// The outcome of a load or unload action (`:load`, `:unload`).
sealed class ExtensionActionResult {
  const new();
}

/// The action applied; [view] is the extension in its new lifecycle state.
final class ExtensionActionApplied extends ExtensionActionResult {
  /// Creates an applied result for [view].
  const new(this.view);

  /// The extension in its new state.
  final ExtensionView view;
}

/// The extension is not available to act on: it is not loaded (unload) or its
/// module cannot be resolved (load). A 503 in the route
/// (`extension_unavailable`).
final class ExtensionUnavailable extends ExtensionActionResult {
  /// Creates an unavailable result.
  const new();
}

/// The load was rejected: a duplicate tool name, a signature or permission
/// check failed, or a profile rule would lower a loaded tool's risk. A 400 in
/// the route (`invalid_request`); [message] carries the reason when the daemon
/// knows it.
final class ExtensionActionRejected extends ExtensionActionResult {
  /// Creates a rejected result with an optional [message].
  const new({this.message});

  /// The reason the load was rejected, or `null` for the generic error code.
  final String? message;
}

/// The outcome of delivering a verified webhook body to a trigger
/// (docs/plan/M9.md Step 5).
enum WebhookDelivery {
  /// A run started.
  started,

  /// The trigger is disabled; no run started (a 409 in the route).
  disabled,

  /// The cubit dropped the event (depth or rate limit); no run started (a 429
  /// in the route).
  dropped,
}

/// The resource seam behind `POST /v1/triggers/{id}/webhook`
/// (docs/spec/api.md, section 16.3; docs/plan/M9.md Step 5).
///
/// The route reads the raw body, asks the port for the trigger's resolved HMAC
/// secret, verifies the `X-AlteriOne-Signature` header itself, and only then
/// calls [deliver]. The daemon implements this over `TriggersCubit` and the
/// loaded [TriggerSpec]s; a test supplies a fake. The secret is the in-memory
/// `webhookSecret` resolved host-side from `${env:...}` and is never logged.
abstract interface class WebhookResourcePort {
  /// The resolved HMAC secret bytes for the webhook trigger [id], or `null`
  /// when no webhook trigger with that id is loaded (a 404 in the route).
  List<int>? webhookSecret(String id);

  /// Delivers a verified webhook [body] for trigger [id], starting a run through
  /// the cubit when the trigger is enabled and the event is within the depth and
  /// rate limits. Returns [WebhookDelivery.started] when a run started,
  /// [WebhookDelivery.disabled] when the trigger's spec is disabled, and
  /// [WebhookDelivery.dropped] when the cubit dropped the event.
  Future<WebhookDelivery> deliver(String id, List<int> body);
}

/// The resource seam behind the `/v1/extensions` routes (docs/spec/api.md,
/// section 16.3).
///
/// The daemon (M4 Step 9) implements this over `ExtensionsBloc`; tests
/// implement it as a fake. [listExtensions] reads the registry (`read` scope);
/// [loadExtension] and [unloadExtension] drive the bloc's load/drain path
/// (`admin` scope). Loading resolves the module, spawns and verifies it, and
/// registers it; unloading drains it to `stopped`.
abstract interface class ExtensionResourcePort {
  /// Lists the registered extensions and their lifecycle state.
  Future<List<ExtensionView>> listExtensions();

  /// Loads the extension [id]: resolves its module, spawns and verifies it, and
  /// registers it. Returns [ExtensionActionRejected] on a duplicate name or a
  /// signature/permission failure, and [ExtensionUnavailable] when the module
  /// cannot be resolved.
  Future<ExtensionActionResult> loadExtension(String id);

  /// Unloads the extension [id]: drains it to `stopped`. Returns
  /// [ExtensionUnavailable] when it is not loaded.
  Future<ExtensionActionResult> unloadExtension(String id);
}

/// A trigger as `GET /v1/triggers` reports it (docs/spec/api.md, section 16.3;
/// docs/plan/M9.md Step 6).
///
/// Interim wire DTO, same seam as [RunCreateRequest]: replace with the
/// schemantic trigger DTO from `packages/contracts` when it is added. The JSON
/// field names `id`, `profile`, `enabled`, `last_fired`, and `next_fire` are
/// the intended contract; every key is always present so the shape is stable
/// for golden tests. `last_fired` and `next_fire` are ISO-8601 strings or
/// `null` when the trigger has never fired or is not scheduled.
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
  /// scheduled (for example a webhook trigger).
  final DateTime? nextFire;

  /// The JSON object for this view.
  Map<String, Object?> toJson() => {
    'id': id,
    'profile': profile,
    'enabled': enabled,
    'last_fired': lastFired?.toUtc().toIso8601String(),
    'next_fire': nextFire?.toUtc().toIso8601String(),
  };
}

/// The outcome of enabling or disabling a trigger.
sealed class TriggerActionResult {
  const new();
}

/// The change applied; [view] is the trigger in its new state.
final class TriggerActionApplied extends TriggerActionResult {
  /// Creates an applied result for [view].
  const new(this.view);

  /// The trigger in its new state.
  final TriggerView view;
}

/// The trigger id is unknown (a 404 in the route).
final class TriggerNotFound extends TriggerActionResult {
  /// Creates a not-found result.
  const new();
}

/// The resource seam behind the `/v1/triggers` routes (docs/spec/api.md,
/// section 16.3; docs/plan/M9.md Step 6).
///
/// The daemon implements this over `TriggersCubit` and the loaded
/// [TriggerSpec]s; tests implement it as a fake. [listTriggers] reads the
/// cubit's status map (`read` scope); [setTriggerEnabled] flips the `enabled`
/// flag through the cubit so the flag is authoritative (`admin` scope).
abstract interface class TriggerResourcePort {
  /// Lists the loaded triggers and their enabled/last-fired state.
  Future<List<TriggerView>> listTriggers();

  /// Enables or disables the trigger [id] and returns its new view, or
  /// [TriggerNotFound] when the id is unknown.
  Future<TriggerActionResult> setTriggerEnabled(String id, bool enabled);
}

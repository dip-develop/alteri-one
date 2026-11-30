// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// `alterione runs` — inspect and drive task runs
/// (docs/spec/clients-cli.md, section 19; docs/spec/api.md, section 16.3).
///
/// The subcommands map to the `/v1/runs` resources: `ls` lists runs, `show`
/// reads one, `cancel`/`pause`/`resume` drive its lifecycle, `checkpoints`
/// lists its checkpoints, and `restore` rolls it back to a checkpoint. The
/// daemon-unavailable, authentication, and configuration exit codes come from
/// the shared [Command.guarded] mapping; a missing or unknown argument is a
/// usage error raised by the dispatcher before this command runs.
library;

import 'dart:convert';

import 'package:alteri_one_client/alteri_one_client.dart';

import '../command.dart';
import '../exit_code.dart';

/// One `alterione runs` subcommand, parsed by the dispatcher.
sealed class RunsAction {
  const new();
}

/// `runs ls` — list runs, optionally filtered by [state] and capped at [limit].
final class RunsList extends RunsAction {
  const new({this.state, this.limit});
  final String? state;
  final int? limit;
}

/// `runs show <id>` — read one run.
final class RunsShow extends RunsAction {
  const new(this.runId);
  final String runId;
}

/// `runs cancel <id>` — cancel a run.
final class RunsCancel extends RunsAction {
  const new(this.runId);
  final String runId;
}

/// `runs pause <id>` — pause a run at the next step boundary.
final class RunsPause extends RunsAction {
  const new(this.runId);
  final String runId;
}

/// `runs resume <id>` — resume a paused run from its transcript.
final class RunsResume extends RunsAction {
  const new(this.runId);
  final String runId;
}

/// `runs checkpoints <id>` — list a run's checkpoints.
final class RunsCheckpoints extends RunsAction {
  const new(this.runId);
  final String runId;
}

/// `runs restore <id> <checkpoint>` — roll a run back to a checkpoint.
final class RunsRestore extends RunsAction {
  const new(this.runId, this.checkpointId);
  final String runId;
  final String checkpointId;
}

/// Runs the parsed [action] against the daemon and returns the exit code.
final class RunsCommand extends Command {
  /// Creates the runs command.
  const new({
    required super.io,
    required super.baseUrl,
    required super.token,
    required super.buildClient,
    required this.action,
    super.jsonOutput,
  });

  /// The parsed subcommand.
  final RunsAction action;

  @override
  Future<int> execute() => guarded(() async {
    final AlteriOneClient client = openClient();
    try {
      return switch (action) {
        RunsList(:final state, :final limit) => await _list(
          client,
          state,
          limit,
        ),
        RunsShow(:final runId) => await _show(client, runId),
        RunsCancel(:final runId) => await _drive(
          client,
          runId,
          'cancelled',
          client.cancelRun,
        ),
        RunsPause(:final runId) => await _drive(
          client,
          runId,
          'paused',
          client.pauseRun,
        ),
        RunsResume(:final runId) => await _drive(
          client,
          runId,
          'resumed',
          client.resumeRun,
        ),
        RunsCheckpoints(:final runId) => await _checkpoints(client, runId),
        RunsRestore(:final runId, :final checkpointId) => await _restore(
          client,
          runId,
          checkpointId,
        ),
      };
    } finally {
      client.close();
    }
  });

  Future<int> _list(AlteriOneClient client, String? state, int? limit) async {
    final List<RunView> runs = await client.listRuns(
      state: state,
      limit: limit,
    );
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'runs': runs.map((run) => run.toJson()).toList(),
        }),
      );
      return ExitCode.success;
    }
    if (runs.isEmpty) {
      io.out.writeln('no runs');
      return ExitCode.success;
    }
    for (final RunView run in runs) {
      io.out.writeln(
        '${run.id}  ${run.state}  ${run.profile}  '
        '${run.createdAt.toIso8601String()}  steps=${run.steps}',
      );
    }
    return ExitCode.success;
  }

  Future<int> _show(AlteriOneClient client, String runId) async {
    final RunView run = await client.getRun(runId);
    if (jsonOutput) {
      io.out.writeln(jsonEncode(run.toJson()));
      return ExitCode.success;
    }
    io.out.writeln('run ${run.id}');
    io.out.writeln('  state    : ${run.state}');
    io.out.writeln('  profile  : ${run.profile}');
    io.out.writeln('  created  : ${run.createdAt.toIso8601String()}');
    io.out.writeln('  steps    : ${run.steps}');
    if (run.sessionId != null) io.out.writeln('  session  : ${run.sessionId}');
    if (run.result != null) io.out.writeln('  result   : ${run.result}');
    if (run.changedFiles.isNotEmpty) {
      io.out.writeln('  changed  : ${run.changedFiles.join(', ')}');
    }
    return ExitCode.success;
  }

  Future<int> _drive(
    AlteriOneClient client,
    String runId,
    String verb,
    Future<RunView> Function(String id) action,
  ) async {
    final RunView run = await action(runId);
    if (jsonOutput) {
      io.out.writeln(jsonEncode(run.toJson()));
      return ExitCode.success;
    }
    io.out.writeln('run ${run.id} $verb (state ${run.state})');
    return ExitCode.success;
  }

  Future<int> _checkpoints(AlteriOneClient client, String runId) async {
    final List<CheckpointView> checkpoints = await client.getCheckpoints(runId);
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'checkpoints': checkpoints.map((cp) => cp.toJson()).toList(),
        }),
      );
      return ExitCode.success;
    }
    if (checkpoints.isEmpty) {
      io.out.writeln('no checkpoints');
      return ExitCode.success;
    }
    for (final CheckpointView cp in checkpoints) {
      final String files = cp.files
          .map((f) => f.restorable ? f.path : '${f.path} (not restorable)')
          .join(', ');
      io.out.writeln(
        '${cp.cpId}  ${cp.at.toIso8601String()}  seq=${cp.transcriptSeq}  '
        'files=$files',
      );
    }
    return ExitCode.success;
  }

  Future<int> _restore(
    AlteriOneClient client,
    String runId,
    String checkpointId,
  ) async {
    final RunView run = await client.restoreCheckpoint(runId, checkpointId);
    if (jsonOutput) {
      io.out.writeln(jsonEncode(run.toJson()));
      return ExitCode.success;
    }
    io.out.writeln(
      'run ${run.id} restored to checkpoint $checkpointId '
      '(state ${run.state})',
    );
    return ExitCode.success;
  }
}

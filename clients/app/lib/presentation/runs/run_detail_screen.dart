// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/checkpoint_info.dart';
import '../../domain/run_info.dart';
import '../../domain/run_state.dart';
import 'runs_bloc.dart';

/// The detail pane for the selected run: state, steps, changed files, result,
/// taint labels, lifecycle actions, and checkpoints.
final class RunDetailScreen extends StatefulWidget {
  const new({super.key});

  @override
  State<RunDetailScreen> createState() => _RunDetailScreenState();
}

final class _RunDetailScreenState extends State<RunDetailScreen> {
  String? _loadedRunId;

  @override
  void initState() {
    super.initState();
    _loadCheckpoints(context.read<RunsBloc>().state.selected);
  }

  void _loadCheckpoints(RunInfo? run) {
    if (run == null || run.id == _loadedRunId) return;
    _loadedRunId = run.id;
    context.read<RunsBloc>().add(CheckpointsLoadRequested(runId: run.id));
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<RunsBloc, RunsState>(
      listenWhen: (previous, current) =>
          previous.selected?.id != current.selected?.id,
      listener: (context, state) => _loadCheckpoints(state.selected),
      child: BlocBuilder<RunsBloc, RunsState>(
        builder: (context, state) {
          final RunInfo? run = state.selected;
          if (run == null) {
            final ThemeData theme = Theme.of(context);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text('Select a run.'),
                if (state.error != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    state.error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
              ],
            );
          }
          return _RunDetailBody(run: run, state: state);
        },
      ),
    );
  }
}

final class _RunDetailBody extends StatelessWidget {
  const new({required this.run, required this.state});

  final RunInfo run;
  final RunsState state;

  bool get _busy => state.pendingAction != null && state.pendingRunId == run.id;

  bool get _canPause => !_busy && run.state == RunState.running;

  bool get _canResume => !_busy && run.state == RunState.paused;

  bool get _canCancel =>
      !_busy &&
      (run.state == RunState.running ||
          run.state == RunState.waitingApproval ||
          run.state == RunState.paused);

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final RunsBloc bloc = context.read<RunsBloc>();
    return ListView(
      padding: const EdgeInsets.all(8),
      children: <Widget>[
        Text('Run ${run.id}', style: theme.textTheme.titleMedium),
        Text('Profile: ${run.profile}'),
        Text('State: ${run.state}'),
        Text('Steps: ${run.steps}'),
        Text(_taintLabels(run)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton(
              onPressed: _canPause
                  ? () => bloc.add(RunPauseRequested(runId: run.id))
                  : null,
              child: const Text('Pause'),
            ),
            FilledButton(
              onPressed: _canResume
                  ? () => bloc.add(RunResumeRequested(runId: run.id))
                  : null,
              child: const Text('Resume'),
            ),
            FilledButton(
              onPressed: _canCancel
                  ? () => bloc.add(RunCancelRequested(runId: run.id))
                  : null,
              child: const Text('Cancel'),
            ),
          ],
        ),
        if (_busy) ...<Widget>[
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
        ],
        if (state.error != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(state.error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        if (run.changedFiles.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          const Text('Changed files:'),
          for (final String path in run.changedFiles) Text(path),
        ],
        if (run.result != null) ...<Widget>[
          const SizedBox(height: 12),
          const Text('Result:'),
          SelectableText(run.result!),
        ],
        const SizedBox(height: 16),
        Text('Checkpoints', style: theme.textTheme.titleMedium),
        if (state.checkpointsLoading) const LinearProgressIndicator(),
        if (state.checkpointsError != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            state.checkpointsError!,
            style: TextStyle(color: theme.colorScheme.error),
          ),
          TextButton(
            onPressed: () => bloc.add(CheckpointsLoadRequested(runId: run.id)),
            child: const Text('Retry'),
          ),
        ],
        if (!state.checkpointsLoading &&
            state.checkpointsError == null &&
            state.checkpoints.isEmpty)
          const Text('No checkpoints.'),
        for (final CheckpointInfo checkpoint in state.checkpoints)
          _CheckpointTile(runId: run.id, checkpoint: checkpoint, busy: _busy),
      ],
    );
  }

  static String _taintLabels(RunInfo run) {
    final List<String>? taints = run.taints;
    if (taints == null) return 'Taint labels: not available';
    return taints.isEmpty
        ? 'Taint labels: none'
        : 'Taint labels: ${taints.join(', ')}';
  }
}

final class _CheckpointTile extends StatelessWidget {
  const new({
    required this.runId,
    required this.checkpoint,
    required this.busy,
  });

  final String runId;
  final CheckpointInfo checkpoint;
  final bool busy;

  bool get _canRestore => !busy && checkpoint.restorable;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(child: Text(checkpoint.id)),
                TextButton(
                  onPressed: _canRestore ? () => _confirm(context) : null,
                  child: const Text('Restore'),
                ),
              ],
            ),
            Text(
              '${checkpoint.files.length} files at transcript '
              '${checkpoint.transcriptSeq}',
            ),
            for (final CheckpointFileInfo file in checkpoint.files)
              Text(
                file.marker == null
                    ? file.path
                    : '${file.path} (${file.marker})',
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirm(BuildContext context) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Restore checkpoint?'),
        content: Text(
          'This rolls the run back to ${checkpoint.id}. '
          'The current files are replaced.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    context.read<RunsBloc>().add(
      CheckpointRestoreRequested(
        runId: runId,
        checkpointId: checkpoint.id,
        confirmed: true,
      ),
    );
  }
}

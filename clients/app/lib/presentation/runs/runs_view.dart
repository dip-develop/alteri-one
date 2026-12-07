// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/run_info.dart';
import 'run_form.dart';
import 'runs_bloc.dart';

/// The right pane: the run list, the selected run's detail, and the start form.
final class RunsView extends StatelessWidget {
  /// Creates the runs pane.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<RunsBloc, RunsState>(
      builder: (context, state) {
        final ThemeData theme = Theme.of(context);
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('Runs', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              const RunForm(),
              if (state.error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  state.error!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
              const SizedBox(height: 8),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(child: _RunList(runs: state.runs)),
                    const VerticalDivider(width: 1),
                    Expanded(child: _RunDetail(run: state.selected)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

final class _RunList extends StatelessWidget {
  const new({required this.runs});

  final List<RunInfo> runs;

  @override
  Widget build(BuildContext context) {
    if (runs.isEmpty) return const Text('No runs yet.');
    return ListView.builder(
      itemCount: runs.length,
      itemBuilder: (context, index) {
        final RunInfo run = runs[index];
        return ListTile(
          title: Text(run.profile),
          subtitle: Text(run.state),
          onTap: () =>
              context.read<RunsBloc>().add(RunsSelected(runId: run.id)),
        );
      },
    );
  }
}

final class _RunDetail extends StatelessWidget {
  const new({required this.run});

  final RunInfo? run;

  @override
  Widget build(BuildContext context) {
    final RunInfo? run = this.run;
    if (run == null) return const Text('Select a run.');
    return ListView(
      children: <Widget>[
        Text('Run ${run.id}'),
        Text('Profile: ${run.profile}'),
        Text('State: ${run.state}'),
        Text('Steps: ${run.steps}'),
        if (run.changedFiles.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          const Text('Changed files:'),
          for (final String path in run.changedFiles) Text(path),
        ],
        if (run.result != null) ...<Widget>[
          const SizedBox(height: 8),
          const Text('Result:'),
          SelectableText(run.result!),
        ],
      ],
    );
  }
}

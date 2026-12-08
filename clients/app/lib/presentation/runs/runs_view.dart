// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/run_info.dart';
import 'run_detail_screen.dart';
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
              const SizedBox(height: 8),
              _StateFilter(filter: state.filter),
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
                    Expanded(
                      child: _RunList(runs: state.runs, loading: state.loading),
                    ),
                    const VerticalDivider(width: 1),
                    const Expanded(child: RunDetailScreen()),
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

final class _StateFilter extends StatelessWidget {
  const new({required this.filter});

  final String? filter;

  static const List<String> _states = <String>[
    'queued',
    'running',
    'waitingApproval',
    'paused',
    'completed',
    'failed',
    'cancelled',
    'budgetExceeded',
    'interrupted',
  ];

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        const Text('State:'),
        const SizedBox(width: 8),
        DropdownButton<String?>(
          value: filter,
          onChanged: (String? value) =>
              context.read<RunsBloc>().add(RunsFilterChanged(value)),
          items: <DropdownMenuItem<String?>>[
            const DropdownMenuItem<String?>(child: Text('All')),
            for (final String state in _states)
              DropdownMenuItem<String?>(value: state, child: Text(state)),
          ],
        ),
      ],
    );
  }
}

final class _RunList extends StatelessWidget {
  const new({required this.runs, required this.loading});

  final List<RunInfo> runs;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    if (loading && runs.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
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

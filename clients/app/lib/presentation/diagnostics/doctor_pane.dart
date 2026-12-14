// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_design/alteri_one_design.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/doctor_report.dart';
import '../../domain/read_only_notice.dart';
import 'diagnostics_cubit.dart';

/// The doctor section of the diagnostics pane: the check table and the scopes
/// the token grants.
///
/// The report is fetched over REST only; there is no live topic for it, so the
/// pane reloads on open and when Refresh is pressed.
final class DoctorPane extends StatelessWidget {
  /// Creates the doctor section.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<DiagnosticsCubit, DiagnosticsSnapshot>(
      builder: (context, state) {
        final ThemeData theme = Theme.of(context);
        final DiagnosticsCubit cubit = context.read<DiagnosticsCubit>();
        final DoctorReport? report = state.report;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text('Doctor', style: theme.textTheme.titleMedium),
                ),
                TextButton(
                  onPressed: state.loading ? null : cubit.load,
                  child: const Text('Refresh'),
                ),
              ],
            ),
            if (state.loading) const LinearProgressIndicator(),
            if (state.readOnly)
              Row(
                children: <Widget>[
                  Icon(
                    Icons.lock_outline,
                    size: 16,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      readOnlyNotice,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ],
              ),
            if (state.error != null) ...<Widget>[
              Text(
                state.error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
              TextButton(onPressed: cubit.load, child: const Text('Retry')),
            ],
            if (state.loaded &&
                !state.readOnly &&
                state.error == null &&
                report == null)
              const Text('No report loaded.'),
            if (report != null) ...<Widget>[
              Text(
                'Scopes: ${report.scopes.isEmpty ? 'none' : report.scopes.join(', ')}',
              ),
              const SizedBox(height: 8),
              _CheckTable(checks: report.checks),
            ],
          ],
        );
      },
    );
  }
}

final class _CheckTable extends StatelessWidget {
  const new({required this.checks});

  final List<DoctorCheck> checks;

  @override
  Widget build(BuildContext context) {
    return DataTable(
      columnSpacing: 24,
      columns: const <DataColumn>[
        DataColumn(label: Text('Check')),
        DataColumn(label: Text('Status')),
        DataColumn(label: Text('Detail')),
      ],
      rows: <DataRow>[
        for (final DoctorCheck check in checks)
          DataRow(
            cells: <DataCell>[
              DataCell(Text(check.name)),
              DataCell(_StatusCell(check: check)),
              DataCell(Text(check.detail)),
            ],
          ),
      ],
    );
  }
}

final class _StatusCell extends StatelessWidget {
  const new({required this.check});

  final DoctorCheck check;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color? color = _statusColor(context, check.status);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (check.failed) ...<Widget>[
          Icon(Icons.error_outline, size: 16, color: theme.colorScheme.error),
          const SizedBox(width: 4),
        ],
        Text(check.statusName, style: TextStyle(color: color)),
      ],
    );
  }

  static Color? _statusColor(BuildContext context, DoctorCheckStatus status) {
    final ThemeData theme = Theme.of(context);
    final AlteriOneTokens? tokens = theme.extension<AlteriOneTokens>();
    return switch (status) {
      DoctorCheckStatus.ok => tokens?.success,
      DoctorCheckStatus.warn => tokens?.warning,
      DoctorCheckStatus.fail => theme.colorScheme.error,
      DoctorCheckStatus.skipped || DoctorCheckStatus.unknown => null,
    };
  }
}

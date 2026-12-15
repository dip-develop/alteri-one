// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/approval_info.dart';
import '../../domain/read_only_notice.dart';
import 'approval_card.dart';
import 'approvals_bloc.dart';

/// The approvals pane: every tool call still waiting for the owner's
/// decision, refreshed on open and on Refresh, with live approvals folded
/// in by the bloc.
///
/// A token lacking the `read` or `approve` scope leaves the pane read-only
/// behind a notice instead of an error dialog.
final class ApprovalsScreen extends StatefulWidget {
  /// Creates the approvals pane.
  const new({super.key});

  @override
  State<ApprovalsScreen> createState() => _ApprovalsScreenState();
}

final class _ApprovalsScreenState extends State<ApprovalsScreen> {
  @override
  void initState() {
    super.initState();
    context.read<ApprovalsBloc>().add(const ApprovalsLoadRequested());
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ApprovalsBloc, ApprovalsState>(
      builder: (context, state) {
        final ThemeData theme = Theme.of(context);
        final ApprovalsBloc bloc = context.read<ApprovalsBloc>();
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text('Approvals', style: theme.textTheme.titleLarge),
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: 'Refresh',
                    onPressed: state.loading
                        ? null
                        : () => bloc.add(const ApprovalsLoadRequested()),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (state.loading && !state.loaded)
                const LinearProgressIndicator(),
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
                        state.readOnlyMessage ?? readOnlyNotice,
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
                TextButton(
                  onPressed: () => bloc.add(const ApprovalsLoadRequested()),
                  child: const Text('Retry'),
                ),
              ],
              if (state.loaded &&
                  !state.readOnly &&
                  state.error == null &&
                  state.approvals.isEmpty)
                const Text('No pending approvals.'),
              Expanded(
                child: ListView(
                  children: <Widget>[
                    for (final ApprovalInfo approval in state.approvals)
                      ApprovalCard(approval: approval, state: state),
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

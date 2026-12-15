// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/approval_info.dart';
import 'approvals_bloc.dart';

/// One pending approval: the tool, its readable input, and the owner's
/// Approve and Deny decisions, sent straight to the bloc with no dialog.
final class ApprovalCard extends StatelessWidget {
  const new({required this.approval, required this.state, super.key});

  /// The pending approval this card decides.
  final ApprovalInfo approval;

  /// The pane state deciding whether the buttons are enabled and which card
  /// a decision is in flight for.
  final ApprovalsState state;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ApprovalsBloc bloc = context.read<ApprovalsBloc>();
    final bool thisPending = state.pendingId == approval.id;
    final bool disabled = state.readOnly || state.pendingId != null;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(approval.tool, style: theme.textTheme.titleMedium),
            Text('Run ${approval.runId}', style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            _inputText(),
            Text(
              'Deadline: ${approval.deadline.toIso8601String()}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                FilledButton(
                  onPressed: disabled
                      ? null
                      : () => bloc.add(
                          ApprovalDecisionRequested(
                            id: approval.id,
                            approved: true,
                          ),
                        ),
                  child: const Text('Approve'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: disabled
                      ? null
                      : () => bloc.add(
                          ApprovalDecisionRequested(
                            id: approval.id,
                            approved: false,
                          ),
                        ),
                  child: const Text('Deny'),
                ),
                if (thisPending) ...<Widget>[
                  const SizedBox(width: 8),
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _inputText() {
    final Object? input = approval.input;
    if (input == null) return const Text('Input: not available');
    return SelectableText(_formatInput(input));
  }

  static String _formatInput(Object input) {
    try {
      return const JsonEncoder.withIndent('  ').convert(input);
    } on Object {
      return '$input';
    }
  }
}

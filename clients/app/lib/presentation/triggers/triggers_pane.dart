// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/read_only_notice.dart';
import '../../domain/trigger_info.dart';
import 'triggers_cubit.dart';

/// The triggers section of the diagnostics pane.
///
/// The event stream carries no `triggers` topic, so the list is refetched after
/// a toggle instead of following events (docs/spec/api.md, section 16.4). A
/// token lacking the scope a call needs leaves the switches disabled behind
/// a read-only notice instead of an error dialog.
final class TriggersPane extends StatelessWidget {
  /// Creates the triggers section.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<TriggersCubit, TriggersSnapshot>(
      builder: (context, state) {
        final ThemeData theme = Theme.of(context);
        final TriggersCubit cubit = context.read<TriggersCubit>();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text('Triggers', style: theme.textTheme.titleMedium),
                ),
                TextButton(
                  onPressed: state.loading ? null : cubit.load,
                  child: const Text('Refresh'),
                ),
              ],
            ),
            if (state.loading && state.triggers.isEmpty)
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
              TextButton(onPressed: cubit.load, child: const Text('Retry')),
            ],
            if (state.loaded &&
                !state.readOnly &&
                state.error == null &&
                state.triggers.isEmpty)
              const Text('No triggers.'),
            for (final TriggerInfo trigger in state.triggers)
              _TriggerTile(trigger: trigger, state: state),
          ],
        );
      },
    );
  }
}

final class _TriggerTile extends StatelessWidget {
  const new({required this.trigger, required this.state});

  final TriggerInfo trigger;
  final TriggersSnapshot state;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TriggersCubit cubit = context.read<TriggersCubit>();
    final bool busy = state.pendingId == trigger.id;
    final String schedule = <String>[
      trigger.profile,
      trigger.enabled ? 'enabled' : 'disabled',
      if (trigger.lastFired != null)
        'last fired ${trigger.lastFired!.toIso8601String()}',
      if (trigger.nextFire != null)
        'next fire ${trigger.nextFire!.toIso8601String()}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(trigger.id),
                Text(schedule, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          if (busy)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Switch(
              value: trigger.enabled,
              onChanged: state.readOnly || state.pendingId != null
                  ? null
                  : (bool value) => cubit.setEnabled(trigger.id, value),
            ),
        ],
      ),
    );
  }
}

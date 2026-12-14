// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_design/alteri_one_design.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/extension_info.dart';
import '../../domain/read_only_notice.dart';
import 'extensions_cubit.dart';

/// The extensions section of the diagnostics pane.
///
/// The event stream carries no `extensions` topic, so the list changes only
/// when Refresh is pressed (docs/spec/api.md, section 16.4).
final class ExtensionsPane extends StatelessWidget {
  /// Creates the extensions section.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ExtensionsCubit, ExtensionsSnapshot>(
      builder: (context, state) {
        final ThemeData theme = Theme.of(context);
        final ExtensionsCubit cubit = context.read<ExtensionsCubit>();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text('Extensions', style: theme.textTheme.titleMedium),
                ),
                TextButton(
                  onPressed: state.loading ? null : cubit.load,
                  child: const Text('Refresh'),
                ),
              ],
            ),
            if (state.loading && state.extensions.isEmpty)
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
                state.extensions.isEmpty)
              const Text('No extensions.'),
            for (final ExtensionInfo extension in state.extensions)
              _ExtensionTile(extension: extension),
          ],
        );
      },
    );
  }
}

final class _ExtensionTile extends StatelessWidget {
  const new({required this.extension});

  final ExtensionInfo extension;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color? stateColor = _stateColor(context, extension.state);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: <Widget>[
          if (extension.state == ExtensionState.crashed) ...<Widget>[
            Icon(Icons.error_outline, size: 16, color: theme.colorScheme.error),
            const SizedBox(width: 4),
          ],
          Expanded(child: Text(extension.id)),
          Text(extension.stateName, style: TextStyle(color: stateColor)),
        ],
      ),
    );
  }

  static Color? _stateColor(BuildContext context, ExtensionState state) {
    final ThemeData theme = Theme.of(context);
    final AlteriOneTokens? tokens = theme.extension<AlteriOneTokens>();
    return switch (state) {
      ExtensionState.loaded => tokens?.success,
      ExtensionState.draining => tokens?.warning,
      ExtensionState.crashed => theme.colorScheme.error,
      ExtensionState.stopped || ExtensionState.unknown => null,
    };
  }
}

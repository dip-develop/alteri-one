// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../extensions/extensions_cubit.dart';
import '../extensions/extensions_pane.dart';
import '../triggers/triggers_cubit.dart';
import '../triggers/triggers_pane.dart';
import 'diagnostics_cubit.dart';
import 'doctor_pane.dart';

/// The diagnostics destination: extensions, triggers, and the doctor report in
/// one scrollable pane.
///
/// All three are REST-only — the event stream forwards only `runs` and
/// `approvals` (docs/spec/api.md, section 16.4) — so each section reloads when
/// the pane opens and when its Refresh button is pressed.
final class DiagnosticsScreen extends StatefulWidget {
  /// Creates the diagnostics pane.
  const new({super.key});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

final class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(context.read<ExtensionsCubit>().load());
    unawaited(context.read<TriggersCubit>().load());
    unawaited(context.read<DiagnosticsCubit>().load());
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('Diagnostics', style: theme.textTheme.titleLarge),
          const SizedBox(height: 12),
          const ExtensionsPane(),
          const Divider(height: 24),
          const TriggersPane(),
          const Divider(height: 24),
          const DoctorPane(),
        ],
      ),
    );
  }
}

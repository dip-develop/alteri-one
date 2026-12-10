// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import 'di/injection.dart';
import 'presentation/connection/connection_cubit.dart';
import 'presentation/connection/connection_screen.dart';
import 'presentation/runs/runs_bloc.dart';
import 'presentation/runs/runs_view.dart';
import 'presentation/theme/app_theme.dart';

/// The AlteriOne client shell.
final class AlteriOneApp extends StatelessWidget {
  /// Creates the shell.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<ConnectionCubit>.value(value: getIt<ConnectionCubit>()),
        BlocProvider<RunsBloc>.value(value: getIt<RunsBloc>()),
      ],
      child: MaterialApp(
        title: 'AlteriOne',
        theme: buildAppTheme(),
        home: const AppShell(),
      ),
    );
  }
}

/// The desktop layout: the connection pane beside the runs pane.
///
/// One destination only; chat, approvals, diagnostics, and memory arrive in
/// later batches, so there is no `NavigationRail` yet.
final class AppShell extends StatefulWidget {
  /// Creates the shell body.
  const new({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

final class _AppShellState extends State<AppShell> {
  @override
  void initState() {
    super.initState();
    unawaited(context.read<ConnectionCubit>().connect());
    context.read<RunsBloc>().add(const RunsLoadRequested());
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Row(
        children: <Widget>[
          Expanded(child: ConnectionScreen()),
          VerticalDivider(width: 1),
          Expanded(child: RunsView()),
        ],
      ),
    );
  }
}

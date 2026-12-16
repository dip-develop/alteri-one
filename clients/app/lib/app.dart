// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import 'di/injection.dart';
import 'domain/app_config.dart';
import 'domain/connection_status.dart';
import 'domain/lifecycle_policy.dart';
import 'presentation/approvals/approvals_bloc.dart';
import 'presentation/approvals/approvals_screen.dart';
import 'presentation/chat/chat_bloc.dart';
import 'presentation/chat/chat_screen.dart';
import 'presentation/connection/connection_cubit.dart';
import 'presentation/connection/connection_screen.dart';
import 'presentation/diagnostics/diagnostics_cubit.dart';
import 'presentation/diagnostics/diagnostics_screen.dart';
import 'presentation/extensions/extensions_cubit.dart';
import 'presentation/runs/runs_bloc.dart';
import 'presentation/runs/runs_view.dart';
import 'presentation/theme/app_theme.dart';
import 'presentation/triggers/triggers_cubit.dart';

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
        BlocProvider<ChatBloc>.value(value: getIt<ChatBloc>()),
        BlocProvider<ExtensionsCubit>.value(value: getIt<ExtensionsCubit>()),
        BlocProvider<TriggersCubit>.value(value: getIt<TriggersCubit>()),
        BlocProvider<DiagnosticsCubit>.value(value: getIt<DiagnosticsCubit>()),
        BlocProvider<ApprovalsBloc>.value(value: getIt<ApprovalsBloc>()),
      ],
      child: MaterialApp(
        title: 'AlteriOne',
        theme: buildAppTheme(),
        home: const AppShell(),
      ),
    );
  }
}

/// The desktop layout: a destination rail, the connection pane, and the
/// selected pane (chat, runs, approvals, or diagnostics).
///
/// Memory arrives in a later batch and joins the same rail.
final class AppShell extends StatefulWidget {
  /// Creates the shell body.
  const new({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

final class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _destination = 0;
  late final bool _isMobile;

  @override
  void initState() {
    super.initState();
    _isMobile = getIt<AppConfig>().isMobile;
    WidgetsBinding.instance.addObserver(this);
    unawaited(context.read<ConnectionCubit>().connect());
    context.read<RunsBloc>().add(const RunsLoadRequested());
    context.read<ApprovalsBloc>().add(const ApprovalsLoadRequested());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final AppLifecyclePhase phase = switch (state) {
      AppLifecycleState.resumed => AppLifecyclePhase.resumed,
      AppLifecycleState.inactive => AppLifecyclePhase.inactive,
      AppLifecycleState.paused => AppLifecyclePhase.paused,
      AppLifecycleState.hidden => AppLifecyclePhase.hidden,
      AppLifecycleState.detached => AppLifecyclePhase.detached,
    };
    switch (decideLifecycleAction(isMobile: _isMobile, phase: phase)) {
      case LifecycleAction.suspend:
        unawaited(context.read<ConnectionCubit>().suspend());
      case LifecycleAction.resume:
        unawaited(context.read<ConnectionCubit>().resume());
      case LifecycleAction.none:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<ConnectionCubit, ConnectionSnapshot>(
      // Only a reconnect this cubit observes reaches here; the client's own
      // reconnect is invisible, and the replayed `run.finished` covers it
      // (docs/spec/api.md, section 16.4).
      listenWhen: (previous, current) =>
          previous.status != ConnectionStatus.connected &&
          current.status == ConnectionStatus.connected,
      listener: (context, state) {
        context.read<ChatBloc>().add(const ChatReconnected());
        context.read<ApprovalsBloc>().add(const ApprovalsLoadRequested());
      },
      child: Scaffold(
        body: Row(
          children: <Widget>[
            NavigationRail(
              selectedIndex: _destination,
              onDestinationSelected: (int index) =>
                  setState(() => _destination = index),
              labelType: NavigationRailLabelType.all,
              destinations: const <NavigationRailDestination>[
                NavigationRailDestination(
                  icon: Icon(Icons.chat_bubble_outline),
                  selectedIcon: Icon(Icons.chat_bubble),
                  label: Text('Chat'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.list_alt_outlined),
                  selectedIcon: Icon(Icons.list_alt),
                  label: Text('Runs'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.fact_check_outlined),
                  selectedIcon: Icon(Icons.fact_check),
                  label: Text('Approvals'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.monitor_heart_outlined),
                  selectedIcon: Icon(Icons.monitor_heart),
                  label: Text('Diagnostics'),
                ),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: Row(
                children: <Widget>[
                  const Expanded(child: ConnectionScreen()),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: switch (_destination) {
                      0 => const ChatScreen(),
                      1 => const RunsView(),
                      2 => const ApprovalsScreen(),
                      _ => const DiagnosticsScreen(),
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

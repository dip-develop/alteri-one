// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/app_event.dart';
import '../../domain/connection_status.dart';
import 'connection_cubit.dart';

/// The left pane: connection status, protocol details, health, an event log,
/// and a secret-free diagnostics copy (docs/spec/clients-cli.md, section 20).
final class ConnectionScreen extends StatelessWidget {
  /// Creates the connection pane.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ConnectionCubit, ConnectionSnapshot>(
      builder: (context, state) {
        final ThemeData theme = Theme.of(context);
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('Connection', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              Text('Status: ${_statusLabel(state.status)}'),
              Text('Base URL: ${state.baseUrl ?? 'unknown'}'),
              if (state.message != null)
                Text(
                  state.message!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              if (state.info != null) ...<Widget>[
                Text('Protocol: v${state.info!.protocolVersion}'),
                Text('SDK: ${state.info!.sdk}'),
                Text('Capabilities: ${state.info!.capabilities.join(', ')}'),
              ],
              if (state.health != null) Text('Health: ${state.health}'),
              const SizedBox(height: 8),
              if (state.status == ConnectionStatus.unavailable)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: FilledButton.icon(
                    onPressed: () {
                      unawaited(context.read<ConnectionCubit>().connect());
                    },
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: () {
                  unawaited(
                    Clipboard.setData(ClipboardData(text: state.diagnostics)),
                  );
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy diagnostics'),
              ),
              const SizedBox(height: 8),
              Expanded(child: _EventLog(events: state.events)),
            ],
          ),
        );
      },
    );
  }

  static String _statusLabel(ConnectionStatus status) => switch (status) {
    ConnectionStatus.connecting => 'Connecting',
    ConnectionStatus.connected => 'Connected',
    ConnectionStatus.reconnecting => 'Reconnecting',
    ConnectionStatus.suspended => 'Suspended',
    ConnectionStatus.unavailable => 'Unavailable',
    ConnectionStatus.unauthorized => 'Unauthorized',
    ConnectionStatus.versionMismatch => 'Version mismatch',
    ConnectionStatus.shuttingDown => 'Shutting down',
  };
}

final class _EventLog extends StatelessWidget {
  const new({required this.events});

  final List<AppEvent> events;

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) return const Text('No events yet.');
    return ListView.builder(
      itemCount: events.length,
      itemBuilder: (context, index) => Text(_describe(events[index])),
    );
  }

  static String _describe(AppEvent event) => switch (event) {
    RunStartedEvent(:final runId, :final profile) =>
      'run started $runId ($profile)',
    RunFinishedEvent(:final runId, :final state) =>
      'run $runId finished: $state',
    ApprovalRequestedEvent(:final approvalId, :final tool) =>
      'approval $approvalId requested: $tool',
    ApprovalResolvedEvent(:final approvalId, :final granted) =>
      'approval $approvalId ${granted ? 'granted' : 'denied'}',
    ServerShutdownEvent() => 'server shutting down',
  };
}

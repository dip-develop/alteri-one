// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// `alterione triggers` — list triggers and enable or disable one
/// (docs/spec/clients-cli.md, section 19; docs/spec/api.md, section 16.3).
///
/// The subcommands map to the `/v1/triggers` resources: `ls` lists the loaded
/// triggers, and `enable`/`disable` flip one through `PATCH /v1/triggers/{id}`
/// (scope `admin`). The daemon-unavailable, authentication, and configuration
/// exit codes come from the shared [Command.guarded] mapping; a missing or
/// unknown argument is a usage error raised by the dispatcher before this
/// command runs.
library;

import 'dart:convert';

import 'package:alteri_one_client/alteri_one_client.dart';

import '../command.dart';
import '../exit_code.dart';

/// One `alterione triggers` subcommand, parsed by the dispatcher.
sealed class TriggersAction {
  const new();
}

/// `triggers ls` — list the loaded triggers.
final class TriggersList extends TriggersAction {
  const new();
}

/// `triggers enable <id>` — enable a trigger.
final class TriggersEnable extends TriggersAction {
  const new(this.triggerId);
  final String triggerId;
}

/// `triggers disable <id>` — disable a trigger.
final class TriggersDisable extends TriggersAction {
  const new(this.triggerId);
  final String triggerId;
}

/// Runs the parsed [action] against the daemon and returns the exit code.
final class TriggersCommand extends Command {
  /// Creates the triggers command.
  const new({
    required super.io,
    required super.baseUrl,
    required super.token,
    required super.buildClient,
    required this.action,
    super.jsonOutput,
  });

  /// The parsed subcommand.
  final TriggersAction action;

  @override
  Future<int> execute() => guarded(() async {
    final AlteriOneClient client = openClient();
    try {
      return switch (action) {
        TriggersList() => await _list(client),
        TriggersEnable(:final triggerId) => await _set(client, triggerId, true),
        TriggersDisable(:final triggerId) => await _set(
          client,
          triggerId,
          false,
        ),
      };
    } finally {
      client.close();
    }
  });

  Future<int> _list(AlteriOneClient client) async {
    final List<TriggerView> triggers = await client.listTriggers();
    if (jsonOutput) {
      io.out.writeln(
        jsonEncode(<String, Object?>{
          'triggers': triggers.map((trigger) => trigger.toJson()).toList(),
        }),
      );
      return ExitCode.success;
    }
    if (triggers.isEmpty) {
      io.out.writeln('no triggers');
      return ExitCode.success;
    }
    for (final TriggerView trigger in triggers) {
      io.out.writeln(
        '${trigger.id}  ${trigger.enabled ? 'enabled' : 'disabled'}  '
        'profile=${trigger.profile}  '
        'last_fired=${trigger.lastFired?.toIso8601String() ?? '-'}  '
        'next_fire=${trigger.nextFire?.toIso8601String() ?? '-'}',
      );
    }
    return ExitCode.success;
  }

  Future<int> _set(AlteriOneClient client, String id, bool enabled) async {
    final TriggerView trigger = await client.setTriggerEnabled(id, enabled);
    if (jsonOutput) {
      io.out.writeln(jsonEncode(trigger.toJson()));
      return ExitCode.success;
    }
    io.out.writeln(
      'trigger ${trigger.id} '
      '${trigger.enabled ? 'enabled' : 'disabled'}',
    );
    return ExitCode.success;
  }
}

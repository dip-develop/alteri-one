// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Loads and validates a `triggers/*.yaml` file
/// (docs/spec/prompts-config.md, section 14.1; docs/spikes/m9-triggers-services.md).
///
/// The loader is file-free: it takes the already-parsed `triggers` block (a
/// plain `Map<String, Object?>` with a `triggers` list) and returns the parsed
/// [TriggerSpec] list. It runs the section 14.3 pipeline: substitute
/// `${env:NAME}` (host-side, before validation so a missing variable is
/// reported even when the value would fail a later check), validate the shape
/// against the schemantic schema (which rejects an unknown key through
/// `additionalProperties: false`), then the semantic checks — exactly one of
/// `cron`/`interval`/`webhook` is present, a `cron` expression is valid, a
/// `webhook` carries a non-empty secret, and `max_per_hour` is not negative.
/// A malformed block raises [ConfigurationException].
///
/// The webhook secret is resolved from the environment at load time and lives
/// only in the in-memory [TriggerSpec.webhookSecret]; it never enters YAML, a
/// log, or the model context (section 17.1).
library;

import '../../config/trigger_schema.dart';
import '../../domain/run.dart';
import 'configuration_exception.dart';
import 'profile_loader.dart' show substituteEnvRefs;

/// One validated trigger entry of a `triggers/*.yaml` file (section 14.1).
///
/// A pure value: the loader resolves the schedule source and the webhook secret
/// ref at load, so a caller cannot change a spec by mutating what it passed in.
/// The core never imports a scheduler or an extension (AGENTS.md invariant 1);
/// this type is the serializable hand-off the daemon delivers to the scheduler.
final class TriggerSpec {
  new({
    required this.id,
    required this.profile,
    this.cron,
    this.interval,
    this.webhookSecret,
    this.maxPerHour,
    this.enabled = true,
    this.mode = RunMode.resident,
  });

  /// The stable trigger id, the key of the `trig:{id}` persistence entry.
  final String id;

  /// The profile the trigger starts a run in.
  final String profile;

  /// The cron expression, for example `0 9 * * *`; `null` for the other sources.
  final String? cron;

  /// The interval token, for example `15m`; `null` for the other sources.
  final String? interval;

  /// The resolved webhook HMAC secret, or `null` for a schedule trigger. The
  /// value lives only in memory and is never logged (section 17.1).
  final String? webhookSecret;

  /// The per-trigger rate limit, in fires per hour, or `null` when unlimited.
  final int? maxPerHour;

  /// Whether the trigger is active; `true` when the file omits `enabled`.
  final bool enabled;

  /// The mode a triggered run executes in, taken from the trigger's `mode`
  /// field; defaults to `resident` when the file omits it
  /// (docs/spikes/m9-triggers-services.md, decision 3).
  final RunMode mode;
}

/// Loads a list of [TriggerSpec] from a `triggers` block (section 14.1).
final class TriggerConfigLoader {
  /// The variables `${env:NAME}` resolves to.
  final Map<String, String> env;

  const new({this.env = const {}});

  /// Parses [triggerBlock] (the value of one `triggers/*.yaml` file) into one
  /// [TriggerSpec] per declared trigger.
  ///
  /// Throws [ConfigurationException] when the block fails schema validation (a
  /// wrong type, a missing required field, or an unknown key), references an
  /// environment variable that is not set, declares zero or more than one of
  /// `cron`/`interval`/`webhook`, sets an invalid `cron` expression, sets a
  /// `webhook` without a non-empty secret, or sets a negative `max_per_hour`.
  Future<List<TriggerSpec>> load(Map<String, Object?> triggerBlock) async {
    final Object? substituted = substituteEnvRefs(
      _deepPlain(triggerBlock),
      env,
    );
    if (substituted is! Map<String, Object?>) {
      throw const ConfigurationException(
        'a trigger file must be a YAML mapping',
      );
    }

    final errors = await TriggerConfig.$schema.validate(substituted);
    if (errors.isNotEmpty) {
      throw ConfigurationException(
        'invalid triggers block: '
        '${errors.map((error) => error.toErrorString()).join('; ')}',
      );
    }

    final TriggerConfig config = TriggerConfig.fromJson(substituted);
    final specs = <TriggerSpec>[];
    for (final TriggerFile trigger in config.triggers) {
      specs.add(_map(trigger));
    }
    validateUniqueIds(specs);
    return specs;
  }

  /// Throws [ConfigurationException] when [specs] contains two entries with the
  /// same [TriggerSpec.id]. The daemon calls this over the merged list so a
  /// duplicate across separate `triggers/*.yaml` files is rejected here too.
  void validateUniqueIds(List<TriggerSpec> specs) {
    final seen = <String>{};
    for (final spec in specs) {
      if (!seen.add(spec.id)) {
        throw ConfigurationException('duplicate trigger id "${spec.id}"');
      }
    }
  }

  TriggerSpec _map(TriggerFile trigger) {
    final id = trigger.id;
    final cron = trigger.cron;
    final interval = trigger.interval;
    final webhook = trigger.webhook;

    final scheduleCount = [
      cron,
      interval,
      webhook,
    ].where((source) => source != null).length;
    if (scheduleCount != 1) {
      throw ConfigurationException(
        'trigger "$id" needs exactly one of "cron", "interval", or "webhook", '
        'got $scheduleCount',
      );
    }

    if (cron != null && !_isValidCron(cron)) {
      throw ConfigurationException(
        'trigger "$id" has invalid cron "$cron"; '
        'expected 5 fields like "0 9 * * *"',
      );
    }

    final secret = webhook?.secret;
    if (webhook != null && (secret == null || secret.isEmpty)) {
      throw ConfigurationException(
        'trigger "$id" has a webhook with no "secret" reference',
      );
    }

    final maxPerHour = trigger.maxPerHour;
    if (maxPerHour != null && maxPerHour < 0) {
      throw ConfigurationException(
        'trigger "$id" has a negative "max_per_hour" ($maxPerHour)',
      );
    }

    final mode = _parseMode(id, trigger.mode);

    return TriggerSpec(
      id: id,
      profile: trigger.profile,
      cron: cron,
      interval: interval,
      webhookSecret: secret,
      maxPerHour: maxPerHour,
      enabled: trigger.enabled ?? true,
      mode: mode,
    );
  }

  /// Parses the trigger's `mode` field into a [RunMode]. A `null` field yields
  /// [RunMode.resident]; any value outside `chat`/`task`/`resident` is rejected.
  RunMode _parseMode(String id, String? raw) {
    if (raw == null) return RunMode.resident;
    for (final mode in RunMode.values) {
      if (mode.name == raw) return mode;
    }
    throw ConfigurationException(
      'trigger "$id" has invalid "mode" "$raw"; '
      'expected one of chat, task, resident',
    );
  }

  Map<String, Object?> _deepPlain(Map<Object?, Object?> document) => {
    for (final MapEntry(:key, :value) in document.entries)
      key.toString(): _deepValue(value),
  };

  Object? _deepValue(Object? value) {
    if (value is Map) {
      return _deepPlain(value);
    }
    if (value is List) {
      return [for (final Object? item in value) _deepValue(item)];
    }
    return value;
  }
}

/// The five fields of a cron expression: minute, hour, day-of-month, month,
/// day-of-week.
final RegExp _cronField = RegExp(r'^[0-9*/,\-]+$');

/// A minimal cron check (section 14.1; Step 3 uses a full parser): exactly five
/// whitespace-separated fields, each a non-empty run of digits, `*`, `/`, `,`,
/// or `-`.
bool _isValidCron(String expression) {
  final fields = expression.trim().split(RegExp(r'\s+'));
  if (fields.length != 5) return false;
  return fields.every(_cronField.hasMatch);
}

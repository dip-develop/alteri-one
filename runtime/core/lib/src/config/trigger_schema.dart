// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:schemantic/schemantic.dart';

part 'trigger_schema.g.dart';

/// The JSON Schema of a `triggers/*.yaml` file
/// (docs/spec/prompts-config.md, section 14.1; docs/spikes/m9-triggers-services.md).
///
/// The class describes the shape only. `additionalProperties: false` on every
/// object rejects an unknown key through schema validation (ADR-0015). The
/// schedule source (`cron`/`interval`/`webhook`) stays plain data; the loader
/// enforces that exactly one is present and validates the `cron` expression,
/// the same split the profile loader uses.
@Schema(additionalProperties: false)
abstract class $TriggerConfig {
  /// The triggers declared in the file, each with its own `id`.
  List<$TriggerFile> get triggers;
}

/// One trigger entry of a `triggers/*.yaml` file (section 14.1).
@Schema(additionalProperties: false)
abstract class $TriggerFile {
  /// The stable trigger id, the key of the `trig:{id}` persistence entry.
  String get id;

  /// The profile the trigger starts a run in.
  String get profile;

  /// The cron expression, for example `0 9 * * *`.
  String? get cron;

  /// The interval token, for example `15m`.
  String? get interval;

  /// The run mode the trigger fires in (`chat`/`task`/`resident`); defaults to
  /// `resident` when absent.
  String? get mode;

  /// The webhook configuration; the trigger fires on a signed HTTP request.
  $WebhookConfig? get webhook;

  /// The per-trigger rate limit, in fires per hour.
  @Field(name: 'max_per_hour')
  int? get maxPerHour;

  /// Whether the trigger is active; defaults to `true` when absent.
  @Field(defaultValue: true)
  bool? get enabled;
}

/// The `webhook` block of a trigger (section 14.1).
@Schema(additionalProperties: false)
abstract class $WebhookConfig {
  /// The HMAC secret reference (`${env:NAME}`), resolved host-side at load.
  String get secret;
}

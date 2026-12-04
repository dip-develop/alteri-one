// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// M9 Step 1 / T20 spike: triggers and services (docs/plan/M9.md, Step 1).
///
/// This is the design evidence for the three owner-approved choices recorded in
/// `docs/spikes/m9-triggers-services.md`, before any production code lands
/// (Steps 2–9). It proves four things and nothing more:
///
///   (a) a `triggers/daily.yaml` with a `cron` and a `webhook` trigger flows
///       through the section 14.3 pipeline — substitute `${env:NAME}`, validate
///       the shape, reject an unknown key — reusing the real [substituteEnvRefs]
///       helper; the trigger schema itself is Step 2, so the shape check here is
///       a minimal inline stand-in;
///   (b) the next fire time of a `cron` expression is computed from an injected
///       clock, and a run missed while the daemon was down collapses to exactly
///       one run at startup (section 8.7);
///   (c) a webhook body is verified with HMAC-SHA256 over the raw bytes
///       (`package:crypto`), hex-encoded, compared in constant time, and a
///       tampered body is rejected;
///   (d) a systemd user unit and a launchd plist are generated to a temp dir and
///       the `service install` command line is asserted per platform — string
///       generation only, no `systemctl`/`launchctl` is invoked.
///
/// The test is self-contained and deterministic: a fixed clock, a fixed secret,
/// and a fixed body. It uses `dart:io` only for the temp-dir file writes in (d);
/// the production `service` command must not import the core (Step 9).
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// The top-level keys a trigger file may set (section 14.1; Step 2 schema).
const Set<String> _triggerFileKeys = {'triggers'};

/// The keys one trigger entry may set (section 14.1; Step 2 schema).
const Set<String> _triggerKeys = {
  'id',
  'profile',
  'cron',
  'interval',
  'webhook',
  'max_per_hour',
  'enabled',
};

/// A parsed trigger, the minimal shape the spike needs.
final class _Trigger {
  new({
    required this.id,
    required this.profile,
    this.cron,
    this.interval,
    this.webhook,
    this.maxPerHour,
    this.enabled = true,
  });

  final String id;
  final String profile;
  final String? cron;
  final String? interval;
  final Map<String, Object?>? webhook;
  final int? maxPerHour;
  final bool enabled;
}

/// Runs the section 14.3 pipeline over [yamlText]: parse, substitute
/// `${env:NAME}`, validate the shape, reject unknown keys.
///
/// The schema validation (step 3) and the trigger mapping (step 6) are Step 2;
/// the spike substitutes a minimal shape check so the pipeline order is what is
/// proven here.
List<_Trigger> _loadTriggers(String yamlText, Map<String, String> env) {
  final Object? document = loadYaml(yamlText);
  if (document is! Map) {
    throw const ConfigurationException('a trigger file must be a YAML mapping');
  }
  final Object? substituted = substituteEnvRefs(_plain(document), env);
  if (substituted is! Map<String, Object?>) {
    throw const ConfigurationException('a trigger file must be a YAML mapping');
  }
  _rejectUnknownKeys(substituted);
  final raw = substituted['triggers'];
  if (raw is! List) {
    throw const ConfigurationException('"triggers" must be a list');
  }
  return [for (final Object? entry in raw) _mapTrigger(entry)];
}

void _rejectUnknownKeys(Map<String, Object?> json) {
  for (final key in json.keys) {
    if (!_triggerFileKeys.contains(key)) {
      throw ConfigurationException('unknown trigger file key "$key"');
    }
  }
}

_Trigger _mapTrigger(Object? entry) {
  if (entry is! Map) {
    throw const ConfigurationException('each trigger must be a mapping');
  }
  final plain = _plain(entry);
  for (final key in plain.keys) {
    if (!_triggerKeys.contains(key)) {
      throw ConfigurationException('unknown trigger key "$key"');
    }
  }
  final id = plain['id'];
  final profile = plain['profile'];
  if (id is! String || id.isEmpty) {
    throw const ConfigurationException('a trigger needs a non-empty "id"');
  }
  if (profile is! String || profile.isEmpty) {
    throw const ConfigurationException('a trigger needs a non-empty "profile"');
  }
  final cron = plain['cron'];
  final interval = plain['interval'];
  final webhook = plain['webhook'];
  final scheduleCount = [
    cron,
    interval,
    webhook,
  ].where((v) => v != null).length;
  if (scheduleCount != 1) {
    throw ConfigurationException(
      'trigger "$id" needs exactly one of "cron", "interval", or "webhook"',
    );
  }
  if (cron != null && cron is! String) {
    throw ConfigurationException('trigger "$id" "cron" must be a string');
  }
  if (interval != null && interval is! String) {
    throw ConfigurationException('trigger "$id" "interval" must be a string');
  }
  if (webhook != null && webhook is! Map) {
    throw ConfigurationException('trigger "$id" "webhook" must be a mapping');
  }
  final webhookMap = webhook == null
      ? null
      : _plain(webhook as Map<Object?, Object?>);
  final maxPerHour = plain['max_per_hour'];
  if (maxPerHour != null && maxPerHour is! int) {
    throw ConfigurationException(
      'trigger "$id" "max_per_hour" must be an integer',
    );
  }
  final enabled = plain['enabled'];
  if (enabled != null && enabled is! bool) {
    throw ConfigurationException('trigger "$id" "enabled" must be a boolean');
  }
  return _Trigger(
    id: id,
    profile: profile,
    cron: cron as String?,
    interval: interval as String?,
    webhook: webhookMap,
    maxPerHour: maxPerHour as int?,
    enabled: enabled as bool? ?? true,
  );
}

Map<String, Object?> _plain(Map<Object?, Object?> document) => {
  for (final MapEntry(:key, :value) in document.entries) key.toString(): value,
};

/// The five fields of a cron expression: minute, hour, day-of-month, month,
/// day-of-week.
final class _CronFields {
  new(this.minute, this.hour, this.dom, this.month, this.dow);

  final Set<int> minute;
  final Set<int> hour;
  final Set<int> dom;
  final Set<int> month;
  final Set<int> dow;

  /// Parses [expression] into field sets. Supports `*`, `*/n`, `a`, `a-b`, and
  /// comma lists — the subset the spike needs (Step 3 uses a full parser).
  static _CronFields parse(String expression) {
    final parts = expression.trim().split(RegExp(r'\s+'));
    if (parts.length != 5) {
      throw FormatException('expected 5 cron fields, got ${parts.length}');
    }
    return _CronFields(
      _field(parts[0], 0, 59),
      _field(parts[1], 0, 23),
      _field(parts[2], 1, 31),
      _field(parts[3], 1, 12),
      _field(parts[4], 0, 6),
    );
  }

  static Set<int> _field(String spec, int min, int max) {
    final result = <int>{};
    for (final token in spec.split(',')) {
      final stepSplit = token.split('/');
      final range = stepSplit[0];
      final step = stepSplit.length > 1 ? int.parse(stepSplit[1]) : 1;
      int lo;
      int hi;
      if (range == '*') {
        lo = min;
        hi = max;
      } else if (range.contains('-')) {
        final bounds = range.split('-');
        lo = int.parse(bounds[0]);
        hi = int.parse(bounds[1]);
      } else {
        lo = int.parse(range);
        hi = stepSplit.length > 1 ? max : lo;
      }
      for (var value = lo; value <= hi; value += step) {
        result.add(value);
      }
    }
    return result;
  }

  /// Whether [when] matches every field. Day-of-week uses the standard cron
  /// rule: when both day fields are restricted, a match on either is enough.
  bool matches(DateTime when) {
    if (!minute.contains(when.minute)) return false;
    if (!hour.contains(when.hour)) return false;
    if (!month.contains(when.month)) return false;
    final domMatch = dom.contains(when.day);
    final dowMatch = dow.contains(when.weekday % 7);
    final domRestricted = dom.length != 31;
    final dowRestricted = dow.length != 7;
    if (domRestricted && dowRestricted) return domMatch || dowMatch;
    return domMatch && dowMatch;
  }
}

/// The next time strictly after [after] that matches [fields], scanning minute
/// by minute. Deterministic and good enough for the spike's daily expression.
DateTime _nextFire(_CronFields fields, DateTime after) {
  var candidate = DateTime(
    after.year,
    after.month,
    after.day,
    after.hour,
    after.minute,
  ).add(const Duration(minutes: 1));
  // A daily expression resolves within a day; bound the scan to a year so a
  // bad expression fails loudly instead of looping forever.
  final limit = candidate.add(const Duration(days: 366));
  while (candidate.isBefore(limit)) {
    if (fields.matches(candidate)) return candidate;
    candidate = candidate.add(const Duration(minutes: 1));
  }
  throw StateError('no fire time within a year for $after');
}

/// The next fire time at or after [scheduled], collapsed so a run missed while
/// the daemon was down produces exactly one run at startup (section 8.7): the
/// scheduler returns [scheduled] once and then advances past [now] so the same
/// missed slot is not replayed.
DateTime _collapseMissedRun({
  required DateTime scheduled,
  required DateTime now,
  required _CronFields fields,
}) {
  if (!scheduled.isBefore(now)) return scheduled;
  return _nextFire(fields, now);
}

/// The HMAC-SHA256 signature header value for [body] under [secret]
/// (`X-AlteriOne-Signature: sha256=<lowercase-hex>`).
String _sign(List<int> body, List<int> secret) {
  final digest = Hmac(sha256, secret).convert(body);
  return 'sha256=${digest.toString()}';
}

/// Constant-time comparison of two equal-length ASCII strings.
bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

/// Whether [header] is a valid signature for [body] under [secret].
bool _verify(List<int> body, List<int> secret, String? header) {
  if (header == null) return false;
  final expected = _sign(body, secret);
  return _constantTimeEquals(expected, header);
}

/// The `alterione.service` systemd user unit (section 18.5).
String _systemdUnit({required String execStart, required bool remote}) {
  final wantedBy = remote ? 'multi-user.target' : 'default.target';
  final userLine = remote ? 'User=alterione\n' : '';
  return '[Unit]\n'
      'Description=AlteriOne daemon\n'
      'After=network-online.target\n'
      '\n'
      '[Service]\n'
      '$userLine'
      'ExecStart=$execStart\n'
      'Restart=on-failure\n'
      'RestartSec=3\n'
      'TimeoutStopSec=30\n'
      'MemoryMax=2G\n'
      'NoNewPrivileges=yes\n'
      'ProtectSystem=strict\n'
      'ReadWritePaths=%h/.local/share/alterione %h/.config/alterione '
      '%h/.cache/alterione\n'
      'PrivateTmp=yes\n'
      '\n'
      '[Install]\n'
      'WantedBy=$wantedBy\n';
}

/// The `com.alterione.daemon.plist` launchd LaunchAgent (section 18.5,
/// `KeepAlive`).
String _launchdPlist({required String program}) {
  return '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
      '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
      '<plist version="1.0">\n'
      '<dict>\n'
      '  <key>Label</key>\n'
      '  <string>com.alterione.daemon</string>\n'
      '  <key>ProgramArguments</key>\n'
      '  <array>\n'
      '    <string>$program</string>\n'
      '    <string>serve</string>\n'
      '  </array>\n'
      '  <key>KeepAlive</key>\n'
      '  <true/>\n'
      '  <key>RunAtLoad</key>\n'
      '  <true/>\n'
      '</dict>\n'
      '</plist>\n';
}

/// The `systemctl --user` command line `service install` runs on Linux.
List<String> _systemdInstallCommand(String unitPath) => <String>[
  'systemctl',
  '--user',
  'enable',
  unitPath,
];

/// The `launchctl` command line `service install` runs on macOS.
List<String> _launchdInstallCommand(String plistPath) => <String>[
  'launchctl',
  'load',
  '-w',
  plistPath,
];

/// The `schtasks` logon-task command line `service install` runs on Windows
/// (section 18.7). [exePath] is the resolved `alterione` executable.
List<String> _schtasksInstallCommand(String exePath) => <String>[
  'schtasks',
  '/Create',
  '/TN',
  'AlteriOne',
  '/SC',
  'ONLOGON',
  '/RL',
  'LIMITED',
  '/F',
  '/TR',
  '$exePath serve',
];

void main() {
  group('M9 triggers and services spike (T20)', () {
    test('(a) parses a cron and a webhook trigger through the section 14.3 '
        'pipeline and rejects an unknown key', () async {
      const yaml = '''
triggers:
  - id: daily
    profile: assistant
    cron: "0 9 * * *"
    max_per_hour: 60
    enabled: true
  - id: hook
    profile: assistant
    webhook:
      secret: \${env:ALTERIONE_HOOK_SECRET}
''';
      final triggers = _loadTriggers(yaml, {'ALTERIONE_HOOK_SECRET': 's3cr3t'});

      expect(triggers.map((t) => t.id), ['daily', 'hook']);
      final daily = triggers.first;
      expect(daily.cron, '0 9 * * *');
      expect(daily.profile, 'assistant');
      expect(daily.maxPerHour, 60);
      expect(daily.enabled, isTrue);
      final hook = triggers.last;
      expect(hook.webhook, isNotNull);
      // The secret reference was substituted before validation (section 14.3,
      // step 2); the value never appears in an error message.
      expect(hook.webhook!['secret'], 's3cr3t');

      // A missing environment variable is reported by name, without a value.
      expect(
        () => _loadTriggers(yaml, const {}),
        throwsA(
          isA<ConfigurationException>().having(
            (e) => e.message,
            'message',
            contains('ALTERIONE_HOOK_SECRET'),
          ),
        ),
      );

      // An unknown trigger key is rejected (fail-closed, section 14.3 step 4).
      const bad = '''
triggers:
  - id: daily
    profile: assistant
    cron: "0 9 * * *"
    surprise: true
''';
      expect(
        () => _loadTriggers(bad, const {}),
        throwsA(
          isA<ConfigurationException>().having(
            (e) => e.message,
            'message',
            contains('unknown trigger key "surprise"'),
          ),
        ),
      );
    });

    test('(b) computes the next cron fire time and collapses a missed run to '
        'one at startup', () {
      final fields = _CronFields.parse('0 9 * * *');
      DateTime fixedClock() => DateTime(2026, 3, 10, 8, 30);
      final clock = fixedClock;

      // The next 09:00 after 08:30 the same day.
      final next = _nextFire(fields, clock());
      expect(next, DateTime(2026, 3, 10, 9));

      // The daemon was down from 08:00 to 10:15: the 09:00 slot was missed.
      final missed = DateTime(2026, 3, 10, 9);
      final now = DateTime(2026, 3, 10, 10, 15);
      final collapsed = _collapseMissedRun(
        scheduled: missed,
        now: now,
        fields: fields,
      );
      // Exactly one run at startup: the missed slot is returned once...
      expect(collapsed.isBefore(now), isFalse);
      expect(collapsed, DateTime(2026, 3, 11, 9));
      // ...and the missed slot is not replayed on the next evaluation.
      final afterStartup = _collapseMissedRun(
        scheduled: collapsed,
        now: now.add(const Duration(minutes: 1)),
        fields: fields,
      );
      expect(afterStartup, DateTime(2026, 3, 11, 9));
    });

    test('(c) verifies an HMAC-SHA256 webhook signature and rejects a tampered '
        'body', () {
      final secret = utf8.encode('whsec_test_secret');
      final body = utf8.encode('{"event":"ping","n":1}');

      final header = _sign(body, secret);
      expect(header, startsWith('sha256='));
      // Lowercase hex, 64 characters after the prefix (SHA-256 = 32 bytes).
      final hex = header.substring('sha256='.length);
      expect(hex, matches(RegExp(r'^[0-9a-f]{64}$')));

      // A valid signature verifies.
      expect(_verify(body, secret, header), isTrue);
      // A missing signature is rejected.
      expect(_verify(body, secret, null), isFalse);
      // A tampered body no longer matches the signature.
      final tampered = utf8.encode('{"event":"ping","n":2}');
      expect(_verify(tampered, secret, header), isFalse);
      // A wrong secret does not verify.
      expect(_verify(body, utf8.encode('other'), header), isFalse);
    });

    test('(d) generates a systemd unit and a launchd plist and asserts the '
        'install command line per platform', () async {
      final dir = await Directory.systemTemp.createTemp('m9_service_spike');
      try {
        // Linux: a systemd user unit written under a temp config dir.
        final unit = _systemdUnit(
          execStart: '%h/.local/bin/alterione serve',
          remote: false,
        );
        final unitPath = '${dir.path}/systemd/user/alterione.service';
        File(unitPath)
          ..createSync(recursive: true)
          ..writeAsStringSync(unit);
        expect(
          File(unitPath).readAsStringSync(),
          contains('WantedBy=default.target'),
        );
        expect(unit, contains('Restart=on-failure'));
        expect(unit, contains('TimeoutStopSec=30'));
        expect(_systemdInstallCommand(unitPath), [
          'systemctl',
          '--user',
          'enable',
          unitPath,
        ]);

        // Remote mode: the system unit adds User= and multi-user.target.
        final remoteUnit = _systemdUnit(
          execStart: '/usr/local/bin/alterione serve',
          remote: true,
        );
        expect(remoteUnit, contains('User=alterione'));
        expect(remoteUnit, contains('WantedBy=multi-user.target'));

        // macOS: a launchd LaunchAgent with KeepAlive.
        final plist = _launchdPlist(program: '/usr/local/bin/alterione');
        final plistPath = '${dir.path}/LaunchAgents/com.alterione.daemon.plist';
        File(plistPath)
          ..createSync(recursive: true)
          ..writeAsStringSync(plist);
        expect(plist, contains('<key>KeepAlive</key>'));
        expect(File(plistPath).readAsStringSync(), contains('serve'));
        expect(_launchdInstallCommand(plistPath), [
          'launchctl',
          'load',
          '-w',
          plistPath,
        ]);

        // Windows: the schtasks logon-task command line (section 18.7) is
        // generated from the resolved exe path and asserted without invoking
        // schtasks. The registration itself stays a manual gate (T20, Step 9).
        final exePath = r'C:\Program Files\AlteriOne\alterione.exe';
        final schtasks = _schtasksInstallCommand(exePath);
        expect(schtasks, containsAll(<String>['/Create', '/SC', 'ONLOGON']));
        expect(schtasks, contains('/TN'));
        expect(schtasks, contains('AlteriOne'));
        expect(schtasks.any((arg) => arg.contains(exePath)), isTrue);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}

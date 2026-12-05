// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `/v1/triggers` wiring at the daemon level (docs/spec/api.md, section
/// 16.3; docs/plan/M9.md Step 6): the list join of spec, runtime status, and
/// persisted next-fire; the enable/disable round-trip through `PATCH`; the
/// unknown-id 404; and the `TriggerFired` a scheduled fire publishes with the
/// correct trigger id.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

import '../application/agent_fakes.dart';

void main() {
  late Directory home;

  setUp(() async {
    applyBlocDefaults();
    home = await Directory.systemTemp.createTemp('triggers_resource_test_');
  });

  tearDown(() async {
    if (getIt.isRegistered<HiveJournal>()) {
      await getIt<HiveJournal>().close();
    }
    await getIt.reset();
    if (home.existsSync()) {
      await home.delete(recursive: true);
    }
  });

  HomePaths paths() => HomePaths.resolve(alterioneHome: home.path);

  DaemonConfig config() => DaemonConfig(
    layers: const {},
    profile: const {
      'id': 'assistant',
      'model': 'local',
      'prompt': 'assistant',
      'tools': ['ext__echo'],
      'risk_rules': {'read': 'allow'},
    },
    triggers: [
      TriggerSpec(id: 'daily', profile: 'assistant', cron: '0 9 * * *'),
      TriggerSpec(
        id: 'nightly',
        profile: 'assistant',
        cron: '0 2 * * *',
        enabled: false,
      ),
    ],
  );

  test('list join, enable/disable round-trip, unknown-id 404, and a scheduled '
      'fire publishes TriggerFired with the trigger id', () async {
    // Pre-seed the store so `daily` is due at startup: the scheduler fires
    // it once through the real starter, which publishes `TriggerFired`.
    final seed = await HiveTriggerStore.open(paths().data);
    await seed.write(
      'daily',
      nextFire: DateTime.now().subtract(const Duration(hours: 1)),
    );
    await seed.close();

    final daemon = Daemon(
      paths: paths(),
      config: config(),
      serverInfo: ServerInfo(sdk: '3.14.0', capabilities: const ['sse']),
    );
    await daemon.start(
      llm: FakeLlm(
        (call, messages) => Turn('done', Message.assistant('done'), const []),
      ),
    );
    addTearDown(daemon.stop);

    final token = TokenStore(paths().config).readExisting();
    expect(token, isNotNull);

    // The scheduled fire published `TriggerFired` with the correct id.
    final fired = <TriggerFired>[];
    getIt<StatePublisher>().subscribe(StateTopic.triggers).listen((event) {
      if (event is TriggerFired) fired.add(event);
    });
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (fired.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(fired, hasLength(1));
    expect(fired.single.triggerId, 'daily');
    expect(fired.single.runId, startsWith('run-'));

    // GET /v1/triggers joins spec, runtime status, and persisted next-fire.
    final listed = await _request(
      daemon.port,
      'GET',
      'v1/triggers',
      token: token,
    );
    expect(listed.status, 200);
    final views =
        (jsonDecode(listed.body) as Map<String, Object?>)['triggers']
            as List<Object?>;
    final byId = {
      for (final view in views.cast<Map<String, Object?>>())
        view['id'] as String: view,
    };
    final daily = byId['daily']!;
    expect(daily['profile'], 'assistant');
    expect(daily['enabled'], isTrue);
    expect(daily['last_fired'], isNotNull);
    expect(daily['next_fire'], isNotNull);
    final nightly = byId['nightly']!;
    expect(nightly['enabled'], isFalse);
    expect(nightly['last_fired'], isNull);

    // PATCH disables then re-enables `daily` (the runtime flag round-trips).
    final disable = await _request(
      daemon.port,
      'PATCH',
      'v1/triggers/daily',
      token: token,
      body: {'enabled': false},
    );
    expect(disable.status, 200);
    expect(
      (jsonDecode(disable.body) as Map<String, Object?>)['enabled'],
      isFalse,
    );

    final enable = await _request(
      daemon.port,
      'PATCH',
      'v1/triggers/daily',
      token: token,
      body: {'enabled': true},
    );
    expect(enable.status, 200);
    expect(
      (jsonDecode(enable.body) as Map<String, Object?>)['enabled'],
      isTrue,
    );

    // An unknown id is a 404 with the `trigger_not_found` code.
    final missing = await _request(
      daemon.port,
      'PATCH',
      'v1/triggers/ghost',
      token: token,
      body: {'enabled': true},
    );
    expect(missing.status, 404);
    expect(missing.body, ApiErrorCode.triggerNotFound);
  });
}

/// Issues one HTTP request against the daemon and returns the status and body.
Future<({int status, String body})> _request(
  int port,
  String method,
  String path, {
  String? token,
  Object? body,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(
      method,
      Uri.parse('http://localhost:$port/$path'),
    );
    request.headers.set('host', 'localhost');
    if (token != null) request.headers.set('authorization', 'Bearer $token');
    if (body != null) {
      final encoded = jsonEncode(body);
      request.headers.contentLength = encoded.length;
      request.write(encoded);
    }
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: text);
  } finally {
    client.close();
  }
}

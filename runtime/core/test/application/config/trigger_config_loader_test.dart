// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('TriggerConfigLoader.load', () {
    test('parses a valid block into specs', () async {
      const loader = TriggerConfigLoader(
        env: {'ALTERIONE_HOOK_SECRET': 's3cr3t'},
      );
      final specs = await loader.load(<String, Object?>{
        'triggers': [
          {
            'id': 'daily',
            'profile': 'assistant',
            'cron': '0 9 * * *',
            'max_per_hour': 60,
            'enabled': true,
          },
          {
            'id': 'hook',
            'profile': 'assistant',
            'webhook': {'secret': '\${env:ALTERIONE_HOOK_SECRET}'},
          },
          {'id': 'tick', 'profile': 'assistant', 'interval': '15m'},
        ],
      });

      expect(specs, hasLength(3));

      final daily = specs[0];
      expect(daily.id, 'daily');
      expect(daily.profile, 'assistant');
      expect(daily.cron, '0 9 * * *');
      expect(daily.interval, isNull);
      expect(daily.webhookSecret, isNull);
      expect(daily.maxPerHour, 60);
      expect(daily.enabled, isTrue);

      final hook = specs[1];
      expect(hook.id, 'hook');
      expect(hook.webhookSecret, 's3cr3t');
      expect(hook.cron, isNull);
      // `enabled` defaults to true when the file omits it.
      expect(hook.enabled, isTrue);

      final tick = specs[2];
      expect(tick.interval, '15m');
      expect(tick.cron, isNull);
      expect(tick.maxPerHour, isNull);
    });

    test('a trigger with mode task yields RunMode.task', () async {
      const loader = TriggerConfigLoader();
      final specs = await loader.load(<String, Object?>{
        'triggers': [
          {
            'id': 'daily',
            'profile': 'assistant',
            'cron': '0 9 * * *',
            'mode': 'task',
          },
        ],
      });

      expect(specs.single.mode, RunMode.task);
    });

    test('an unset mode yields RunMode.resident', () async {
      const loader = TriggerConfigLoader();
      final specs = await loader.load(<String, Object?>{
        'triggers': [
          {'id': 'daily', 'profile': 'assistant', 'cron': '0 9 * * *'},
        ],
      });

      expect(specs.single.mode, RunMode.resident);
    });

    test('rejects an invalid mode value', () async {
      const loader = TriggerConfigLoader();
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {
              'id': 'daily',
              'profile': 'assistant',
              'cron': '0 9 * * *',
              'mode': 'bogus',
            },
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('invalid "mode"'),
          ),
        ),
      );
    });

    test('rejects an unknown key', () async {
      const loader = TriggerConfigLoader();
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {
              'id': 'daily',
              'profile': 'assistant',
              'cron': '0 9 * * *',
              'bogus': true,
            },
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('invalid triggers block'),
          ),
        ),
      );
    });

    test('rejects a trigger with both cron and webhook', () async {
      const loader = TriggerConfigLoader(env: {'SECRET': 's3cr3t'});
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {
              'id': 'both',
              'profile': 'assistant',
              'cron': '0 9 * * *',
              'webhook': {'secret': '\${env:SECRET}'},
            },
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('exactly one of'),
          ),
        ),
      );
    });

    test(
      'rejects a trigger with neither cron, interval, nor webhook',
      () async {
        const loader = TriggerConfigLoader();
        expect(
          () => loader.load(<String, Object?>{
            'triggers': [
              {'id': 'none', 'profile': 'assistant'},
            ],
          }),
          throwsA(
            isA<ConfigurationException>().having(
              (error) => error.message,
              'message',
              contains('exactly one of'),
            ),
          ),
        );
      },
    );

    test('rejects an invalid cron', () async {
      const loader = TriggerConfigLoader();
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {'id': 'bad', 'profile': 'assistant', 'cron': 'not a cron'},
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('invalid cron'),
          ),
        ),
      );
    });

    test('rejects a webhook without a secret', () async {
      const loader = TriggerConfigLoader();
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {
              'id': 'hook',
              'profile': 'assistant',
              'webhook': {'secret': ''},
            },
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('no "secret"'),
          ),
        ),
      );
    });

    test('rejects a missing env var and names the variable', () async {
      const loader = TriggerConfigLoader();
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {
              'id': 'hook',
              'profile': 'assistant',
              'webhook': {'secret': '\${env:ALTERIONE_MISSING_SECRET}'},
            },
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('ALTERIONE_MISSING_SECRET'),
          ),
        ),
      );
    });

    test('rejects a duplicate id within one block', () async {
      const loader = TriggerConfigLoader();
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {'id': 'daily', 'profile': 'assistant', 'cron': '0 9 * * *'},
            {'id': 'daily', 'profile': 'assistant', 'interval': '15m'},
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('duplicate trigger id "daily"'),
          ),
        ),
      );
    });

    test('rejects a negative max_per_hour', () async {
      const loader = TriggerConfigLoader();
      expect(
        () => loader.load(<String, Object?>{
          'triggers': [
            {
              'id': 'daily',
              'profile': 'assistant',
              'cron': '0 9 * * *',
              'max_per_hour': -1,
            },
          ],
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('negative "max_per_hour"'),
          ),
        ),
      );
    });
  });

  group('DaemonConfig.triggers', () {
    test('is empty when no triggers are configured', () {
      const config = DaemonConfig(layers: {}, profile: {});
      expect(config.triggers, isEmpty);
    });
  });
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/src/config/trigger_schema.dart';
import 'package:test/test.dart';

void main() {
  group('TriggerConfig schema', () {
    // The section 14.1 example: a cron trigger and a webhook trigger.
    final goodConfig = <String, Object?>{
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
          'webhook': {'secret': 's3cr3t'},
        },
      ],
    };

    test('validate accepts a good config', () async {
      final errors = await TriggerConfig.$schema.validate(goodConfig);
      expect(errors, isEmpty);
    });

    test('validate rejects an unknown key', () async {
      final config = <String, Object?>{
        'triggers': [
          {
            'id': 'daily',
            'profile': 'assistant',
            'cron': '0 9 * * *',
            'unexpected': true,
          },
        ],
      };

      final errors = await TriggerConfig.$schema.validate(config);
      expect(errors, isNotEmpty);
    });
  });
}

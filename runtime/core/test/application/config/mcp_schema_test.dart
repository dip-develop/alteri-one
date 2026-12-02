// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/src/config/mcp_schema.dart';
import 'package:test/test.dart';

void main() {
  group('McpConfig schema', () {
    // The section 28.3 example, with the stdio argv split into `command` and
    // `args` as the schema declares them.
    final goodConfig = <String, Object?>{
      'servers': {
        'issues': {
          'transport': 'stdio',
          'command': 'example-mcp-server',
          'args': ['--stdio'],
          'permissions': [
            'process:example-mcp-server',
            'net:api.example.net',
            'host.secret:ISSUES_TOKEN',
          ],
          'env_allow': ['ISSUES_TOKEN'],
          'tools': {
            'default_risk': 'external',
            'overrides': {'search_issues': 'read', 'create_issue': 'write'},
          },
        },
      },
    };

    test('validate accepts a good config', () async {
      final errors = await McpConfig.$schema.validate(goodConfig);
      expect(errors, isEmpty);
    });

    test('validate rejects an unknown key', () async {
      final config = <String, Object?>{
        'servers': {
          'issues': {
            'transport': 'stdio',
            'command': 'example-mcp-server',
            'unexpected': true,
          },
        },
      };

      final errors = await McpConfig.$schema.validate(config);
      expect(errors, isNotEmpty);
    });
  });
}
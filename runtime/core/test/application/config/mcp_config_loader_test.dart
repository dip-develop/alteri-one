// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('McpConfigLoader.load', () {
    const loader = McpConfigLoader();

    test('parses a valid block into specs', () async {
      final specs = await loader.load(<String, Object?>{
        'servers': {
          'issues': {
            'transport': 'stdio',
            'command': ['example-mcp-server', '--stdio'],
            'args': ['--verbose'],
            'permissions': [
              'process:example-mcp-server',
              'net:api.example.net',
              'host.secret:ISSUES_TOKEN',
            ],
            'env_allow': ['ISSUES_TOKEN'],
            'max_output_bytes': 4096,
            'tools': {
              'default_risk': 'external',
              'overrides': {
                'search_issues': 'external',
                'create_issue': 'destructive',
              },
            },
          },
        },
      });

      expect(specs, hasLength(1));
      final spec = specs.single;
      expect(spec.id, 'issues');
      expect(spec.transport, 'stdio');
      expect(spec.command, ['example-mcp-server', '--stdio']);
      expect(spec.args, ['--verbose']);
      expect(spec.permissions, contains('host.secret:ISSUES_TOKEN'));
      expect(spec.envAllow, ['ISSUES_TOKEN']);
      expect(spec.maxOutputBytes, 4096);
      expect(spec.defaultRisk, Risk.external);
      expect(spec.overrides['search_issues'], Risk.external);
      expect(spec.overrides['create_issue'], Risk.destructive);
    });

    test('parses an http server with a url', () async {
      final specs = await loader.load(<String, Object?>{
        'servers': {
          'remote': {
            'transport': 'http',
            'url': 'https://api.example.net/mcp',
            'permissions': ['net:api.example.net'],
          },
        },
      });

      final spec = specs.single;
      expect(spec.transport, 'http');
      expect(spec.url, 'https://api.example.net/mcp');
      expect(spec.command, isEmpty);
      expect(spec.defaultRisk, isNull);
      expect(spec.overrides, isEmpty);
    });

    test('rejects an unknown key', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['example-mcp-server'],
              'bogus': true,
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('invalid mcp block'),
          ),
        ),
      );
    });

    test('rejects an env_allow name with no host.secret permission', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['example-mcp-server'],
              'permissions': ['process:example-mcp-server'],
              'env_allow': ['ISSUES_TOKEN'],
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('host.secret:ISSUES_TOKEN'),
          ),
        ),
      );
    });

    test('rejects an override that lowers the risk', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['example-mcp-server'],
              'tools': {
                'default_risk': 'external',
                'overrides': {'search_issues': 'read'},
              },
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('lower than default_risk'),
          ),
        ),
      );
    });

    test('rejects an override below the implicit baseline when default_risk is unset', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['example-mcp-server'],
              'tools': {
                'overrides': {'search': 'read'},
              },
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('lower than default_risk'),
          ),
        ),
      );
    });

    test('rejects an invalid risk token', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['example-mcp-server'],
              'tools': {
                'default_risk': 'external',
                'overrides': {'search_issues': 'catastrophic'},
              },
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('unknown risk'),
          ),
        ),
      );
    });

    test('rejects an invalid default_risk token', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'issues': {
              'transport': 'stdio',
              'command': ['example-mcp-server'],
              'tools': {'default_risk': 'nope'},
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('unknown risk'),
          ),
        ),
      );
    });

    test('rejects a stdio server without a command', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'issues': {'transport': 'stdio'},
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('no "command"'),
          ),
        ),
      );
    });

    test('rejects an http server without a url', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'remote': {'transport': 'http'},
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('no "url"'),
          ),
        ),
      );
    });

    test('rejects an invalid transport value', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'weird': {'transport': 'carrier-pigeon'},
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('unknown transport'),
          ),
        ),
      );
    });

    test('preserves an env_allow name literally (no substitution)', () async {
      final specs = await loader.load(<String, Object?>{
        'servers': {
          'issues': {
            'transport': 'stdio',
            'command': ['example-mcp-server', r'--token=${env:ISSUES_TOKEN}'],
            'permissions': ['host.secret:ISSUES_TOKEN'],
            'env_allow': ['ISSUES_TOKEN'],
          },
        },
      });

      final spec = specs.single;
      expect(spec.envAllow, <String>['ISSUES_TOKEN']);
      // No parse-time substitution: the `${env:...}` reference survives.
      expect(spec.command.last, r'--token=${env:ISSUES_TOKEN}');
    });
  });

  group('DaemonConfig.mcpServers', () {
    test('is empty when the mcp block is absent', () {
      const config = DaemonConfig(layers: {}, profile: {});
      expect(config.mcpServers, isEmpty);
    });
  });
}

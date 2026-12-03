// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('LspConfigLoader.load', () {
    const loader = LspConfigLoader();

    test('parses a valid block into specs', () async {
      final specs = await loader.load(<String, Object?>{
        'servers': {
          'dart': {
            'command': ['dart', 'language-server'],
            'languages': ['dart'],
            'root_markers': ['pubspec.yaml'],
            'permissions': ['process:dart', 'host.secret:DART_TOKEN'],
            'env_allow': ['DART_TOKEN'],
            'start': 'on_demand',
            'idle_shutdown': '10m',
          },
        },
      });

      expect(specs, hasLength(1));
      final spec = specs.single;
      expect(spec.id, 'dart');
      expect(spec.command, ['dart', 'language-server']);
      expect(spec.languages, ['dart']);
      expect(spec.rootMarkers, ['pubspec.yaml']);
      expect(spec.permissions, contains('process:dart'));
      expect(spec.envAllow, ['DART_TOKEN']);
      expect(spec.start, 'on_demand');
      expect(spec.idleShutdown, '10m');
    });

    test('defaults the optional fields when omitted', () async {
      final specs = await loader.load(<String, Object?>{
        'servers': {
          'dart': {
            'command': ['dart', 'language-server'],
            'permissions': ['process:dart'],
          },
        },
      });

      final spec = specs.single;
      expect(spec.languages, isEmpty);
      expect(spec.rootMarkers, isEmpty);
      expect(spec.envAllow, isEmpty);
      expect(spec.start, isNull);
      expect(spec.idleShutdown, isNull);
    });

    test('rejects an unknown key', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'dart': {
              'command': ['dart', 'language-server'],
              'permissions': ['process:dart'],
              'bogus': true,
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('invalid lsp block'),
          ),
        ),
      );
    });

    test('rejects an empty command', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'dart': {
              'command': <String>[],
              'permissions': ['process:dart'],
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('empty "command"'),
          ),
        ),
      );
    });

    test('rejects permissions without a process:<id> entry', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'dart': {
              'command': ['dart', 'language-server'],
              'permissions': ['net:api.example.net'],
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('process:dart'),
          ),
        ),
      );
    });

    test('rejects a bad start value', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'dart': {
              'command': ['dart', 'language-server'],
              'permissions': ['process:dart'],
              'start': 'always',
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('unknown start'),
          ),
        ),
      );
    });

    test('rejects a bad idle_shutdown value', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'dart': {
              'command': ['dart', 'language-server'],
              'permissions': ['process:dart'],
              'idle_shutdown': '10x',
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('invalid idle_shutdown'),
          ),
        ),
      );
    });

    test('rejects an env_allow name with no host.secret permission', () async {
      expect(
        () => loader.load(<String, Object?>{
          'servers': {
            'dart': {
              'command': ['dart', 'language-server'],
              'permissions': ['process:dart'],
              'env_allow': ['DART_TOKEN'],
            },
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('host.secret:DART_TOKEN'),
          ),
        ),
      );
    });
  });

  group('DaemonConfig.lspServers', () {
    test('is empty when the lsp block is absent', () {
      const config = DaemonConfig(layers: {}, profile: {});
      expect(config.lspServers, isEmpty);
    });
  });
}

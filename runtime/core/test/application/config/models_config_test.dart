// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

void main() {
  group('ModelsConfigLoader.load', () {
    const loader = ModelsConfigLoader();

    test('parses a valid block into model configs', () async {
      final models = await loader.load(<String, Object?>{
        'local': {
          'provider': 'llama_cpp',
          'base_url': 'http://127.0.0.1:8080/v1',
          'model': 'local',
          'api_key': 'secret-key',
          'timeout_seconds': 120,
          'retry': {'attempts': 3},
          'capabilities': {'native_tools': 'true', 'parallel_tool_calls': true},
        },
      });

      expect(models, hasLength(1));
      final model = models['local']!;
      expect(model.id, 'local');
      expect(model.provider, 'llama_cpp');
      expect(model.baseUrl, 'http://127.0.0.1:8080/v1');
      expect(model.model, 'local');
      expect(model.apiKey, 'secret-key');
      expect(model.timeout, const Duration(seconds: 120));
      expect(model.retryAttempts, 3);
      expect(model.nativeToolsOverride, isTrue);
      expect(model.parallelToolCalls, isTrue);
      expect(model.options, {
        'base_url': 'http://127.0.0.1:8080/v1',
        'model': 'local',
        'api_key': 'secret-key',
        'timeout_seconds': 120,
        'retry': {'attempts': 3},
        'capabilities': {'native_tools': 'true', 'parallel_tool_calls': true},
      });
    });

    test('keeps the provider defaults when optional keys are absent', () async {
      final models = await loader.load(<String, Object?>{
        'local': {
          'provider': 'llama_cpp',
          'base_url': 'http://127.0.0.1:8080/v1',
          'model': 'local',
        },
      });

      final model = models['local']!;
      expect(model.apiKey, isNull);
      expect(model.timeout, const Duration(seconds: 300));
      expect(model.retryAttempts, 2);
      expect(model.nativeToolsOverride, isNull);
      expect(model.parallelToolCalls, isFalse);
      expect(model.options.containsKey('api_key'), isFalse);
    });

    test('parses more than one model entry', () async {
      final models = await loader.load(<String, Object?>{
        'local': {
          'provider': 'llama_cpp',
          'base_url': 'http://127.0.0.1:8080/v1',
          'model': 'local',
        },
        'remote': {
          'provider': 'llama_cpp',
          'base_url': 'https://example.net/v1',
          'model': 'remote',
        },
      });

      expect(models.keys, containsAll(<String>['local', 'remote']));
    });

    test('an empty block yields no models', () async {
      expect(await loader.load(const <String, Object?>{}), isEmpty);
    });

    test('rejects an unknown key and names it', () async {
      expect(
        () => loader.load(<String, Object?>{
          'local': {
            'provider': 'llama_cpp',
            'base_url': 'http://127.0.0.1:8080/v1',
            'model': 'local',
            'bogus': true,
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            allOf(contains('invalid models block'), contains('bogus')),
          ),
        ),
      );
    });

    test('rejects a wrong value type', () async {
      expect(
        () => loader.load(<String, Object?>{
          'local': {
            'provider': 'llama_cpp',
            'base_url': 'http://127.0.0.1:8080/v1',
            'model': 'local',
            'timeout_seconds': 'soon',
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('invalid models block'),
              contains('timeout_seconds'),
              contains('integer'),
            ),
          ),
        ),
      );
    });

    test('rejects a missing required base_url', () async {
      expect(
        () => loader.load(<String, Object?>{
          'local': {'provider': 'llama_cpp', 'model': 'local'},
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            allOf(contains('invalid models block'), contains('base_url')),
          ),
        ),
      );
    });

    test('rejects an invalid native_tools token', () async {
      expect(
        () => loader.load(<String, Object?>{
          'local': {
            'provider': 'llama_cpp',
            'base_url': 'http://127.0.0.1:8080/v1',
            'model': 'local',
            'capabilities': {'native_tools': 'sometimes'},
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            allOf(contains('native_tools'), contains('sometimes')),
          ),
        ),
      );
    });

    test('rejects a negative timeout', () async {
      expect(
        () => loader.load(<String, Object?>{
          'local': {
            'provider': 'llama_cpp',
            'base_url': 'http://127.0.0.1:8080/v1',
            'model': 'local',
            'timeout_seconds': -1,
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            contains('timeout_seconds'),
          ),
        ),
      );
    });

    test('rejects base_url credentials', () async {
      expect(
        () => loader.load(<String, Object?>{
          'local': {
            'provider': 'llama_cpp',
            'base_url': 'http://user:pass@127.0.0.1:8080/v1',
            'model': 'local',
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            allOf(contains('credentials'), contains('api_key')),
          ),
        ),
      );
    });

    test(r'substitutes ${env:NAME} before validation', () async {
      const withEnv = ModelsConfigLoader(env: {'ALTERIONE_LLAMA_KEY': 'k-123'});
      final models = await withEnv.load(<String, Object?>{
        'local': {
          'provider': 'llama_cpp',
          'base_url': 'http://127.0.0.1:8080/v1',
          'model': 'local',
          'api_key': r'${env:ALTERIONE_LLAMA_KEY}',
        },
      });

      expect(models['local']!.apiKey, 'k-123');
    });

    test(r'an unset ${env:NAME} is rejected by name, not value', () async {
      const withEnv = ModelsConfigLoader();
      await expectLater(
        withEnv.load(<String, Object?>{
          'local': {
            'provider': 'llama_cpp',
            'base_url': 'http://127.0.0.1:8080/v1',
            'model': 'local',
            'api_key': r'${env:ALTERIONE_LLAMA_KEY}',
          },
        }),
        throwsA(
          isA<ConfigurationException>().having(
            (error) => error.message,
            'message',
            allOf(contains('ALTERIONE_LLAMA_KEY'), contains('is not set')),
          ),
        ),
      );
    });
  });
}

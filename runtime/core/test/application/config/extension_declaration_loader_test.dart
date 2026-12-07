// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

Matcher throwsBuildException({String? containsText}) {
  final matcher = isA<BuildException>().having(
    (error) => error.message,
    'message',
    contains('invalid extension.yaml'),
  );
  if (containsText == null) return matcher;
  return allOf(
    matcher,
    isA<BuildException>().having(
      (error) => error.message,
      'message',
      contains(containsText),
    ),
  );
}

void main() {
  group('loadExtensionDeclaration', () {
    test('loads a valid declaration without provides', () async {
      final declaration = await loadExtensionDeclaration('''
id: weather
entry: WeatherExtension
permissions: []
''');

      expect(declaration.id, 'weather');
      expect(declaration.entry, 'WeatherExtension');
      expect(declaration.permissions, isEmpty);
      expect(declaration.provides, isNull);
    });

    test('loads provides with memory_backend and lists', () async {
      final declaration = await loadExtensionDeclaration('''
id: memory_hive
entry: HiveMemoryExtension
permissions: []
provides:
  tools: [search]
  triggers: [on_start]
  channels: [cli]
  context: [workspace_files]
  memory_backend: true
  skills: [recall]
''');

      final provides = declaration.provides;
      expect(provides, isNotNull);
      expect(provides!.tools, ['search']);
      expect(provides.triggers, ['on_start']);
      expect(provides.channels, ['cli']);
      expect(provides.context, ['workspace_files']);
      expect(provides.memoryBackend, isTrue);
      expect(provides.skills, ['recall']);
    });

    test('accepts every permission the host API checks', () async {
      final declaration = await loadExtensionDeclaration('''
id: workspace
entry: WorkspaceExtension
permissions:
  - host.memory.read
  - host.memory.write
  - host.shell
  - host.artifact.write
  - net:api.open-meteo.com
  - host.fs:/data
  - host.secret:API_KEY
  - process:p0
''');

      expect(declaration.permissions, hasLength(8));
    });

    test('rejects an unknown key at the top level', () async {
      expect(
        () => loadExtensionDeclaration('''
id: weather
entry: WeatherExtension
permissions: []
bogus: true
'''),
        throwsA(throwsBuildException()),
      );
    });

    test('rejects an unknown key inside provides', () async {
      expect(
        () => loadExtensionDeclaration('''
id: weather
entry: WeatherExtension
permissions: []
provides:
  observes: [run_state]
'''),
        throwsA(throwsBuildException()),
      );
    });

    test('rejects a missing id', () async {
      expect(
        () => loadExtensionDeclaration('''
entry: WeatherExtension
permissions: []
'''),
        throwsA(throwsBuildException(containsText: '"id"')),
      );
    });

    test('rejects an uppercase id', () async {
      expect(
        () => loadExtensionDeclaration('''
id: Weather
entry: WeatherExtension
permissions: []
'''),
        throwsA(throwsBuildException(containsText: '"id"')),
      );
    });

    test('rejects an id starting with a digit', () async {
      expect(
        () => loadExtensionDeclaration('''
id: 1weather
entry: WeatherExtension
permissions: []
'''),
        throwsA(throwsBuildException(containsText: '"id"')),
      );
    });

    test('rejects an id longer than 32 characters', () async {
      expect(
        () => loadExtensionDeclaration('''
id: ${'a' * 33}
entry: WeatherExtension
permissions: []
'''),
        throwsA(throwsBuildException(containsText: '"id"')),
      );
    });

    test('rejects a non-class entry', () async {
      expect(
        () => loadExtensionDeclaration('''
id: weather
entry: weatherExtension
permissions: []
'''),
        throwsA(throwsBuildException(containsText: '"entry"')),
      );
    });

    test('rejects an entry with invalid characters', () async {
      expect(
        () => loadExtensionDeclaration('''
id: weather
entry: Weather-Extension
permissions: []
'''),
        throwsA(throwsBuildException(containsText: '"entry"')),
      );
    });

    test('rejects a permission the host API would not check', () async {
      expect(
        () => loadExtensionDeclaration('''
id: weather
entry: WeatherExtension
permissions: [files:read]
'''),
        throwsA(throwsBuildException(containsText: '"permissions"')),
      );
    });

    test('rejects a permission prefix with an empty argument', () async {
      expect(
        () => loadExtensionDeclaration('''
id: weather
entry: WeatherExtension
permissions: ['net:']
'''),
        throwsA(throwsBuildException(containsText: '"permissions"')),
      );
    });

    test('rejects a YAML list instead of a map', () async {
      expect(
        () => loadExtensionDeclaration('- id: weather\n- entry: Weather\n'),
        throwsA(throwsBuildException()),
      );
    });

    test('rejects malformed YAML', () async {
      expect(
        () => loadExtensionDeclaration('id: [unclosed\n'),
        throwsA(throwsBuildException()),
      );
    });
  });
}

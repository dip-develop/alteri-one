// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Tests for the module manifest builder and validator (issue #222).
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_bin/src/build/build_command.dart';
import 'package:alteri_one_bin/src/build/module_manifest.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

ExtensionDeclaration _declaration({
  String id = 'weather',
  List<String> permissions = const <String>[],
  ExtensionDeclarationProvides? provides,
}) => ExtensionDeclaration(
  id: id,
  entry: 'WeatherExtension',
  permissions: permissions,
  provides: provides,
);

ModuleRecord _record({
  List<RecordedTool> tools = const <RecordedTool>[
    (name: 'forecast', llmName: 'weather__forecast'),
  ],
  List<String> observes = const <String>[],
  bool memoryBackend = false,
}) => ModuleRecord(
  tools: tools,
  observes: observes,
  memoryBackend: memoryBackend,
);

ModuleEntry _entry({
  String id = 'weather',
  List<String> permissions = const <String>[],
  ExtensionDeclarationProvides? provides,
  ModuleRecord? recorded,
}) => ModuleEntry(
  declaration: _declaration(
    id: id,
    permissions: permissions,
    provides: provides,
  ),
  recorded: recorded ?? _record(),
);

void main() {
  group('ModuleRecord.parse', () {
    test('reads the harness JSON', () {
      final ModuleRecord record = ModuleRecord.parse(
        jsonEncode(<String, Object?>{
          'tools': <Map<String, Object?>>[
            <String, Object?>{'name': 'forecast', 'llmName': 'weather__x'},
            <String, Object?>{'name': 'alert', 'llmName': 'weather__alert'},
          ],
          'observes': <String>['runs', 'approvals'],
          'memoryBackend': true,
        }),
      );

      expect(record.tools, <RecordedTool>[
        (name: 'forecast', llmName: 'weather__x'),
        (name: 'alert', llmName: 'weather__alert'),
      ]);
      expect(record.observes, <String>['runs', 'approvals']);
      expect(record.memoryBackend, isTrue);
    });

    test('rejects text that is not JSON', () {
      expect(
        () => ModuleRecord.parse('not json'),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('not valid JSON'),
          ),
        ),
      );
    });

    test('rejects JSON that is not an object', () {
      expect(() => ModuleRecord.parse('[]'), throwsA(isA<BuildException>()));
    });

    test('rejects a non-list "tools"', () {
      expect(
        () => ModuleRecord.parse(
          jsonEncode(<String, Object?>{
            'tools': 'forecast',
            'observes': <String>[],
            'memoryBackend': false,
          }),
        ),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('"tools" must be a list'),
          ),
        ),
      );
    });

    test('rejects a tool without "llmName"', () {
      expect(
        () => ModuleRecord.parse(
          jsonEncode(<String, Object?>{
            'tools': <Map<String, Object?>>[
              <String, Object?>{'name': 'forecast'},
            ],
            'observes': <String>[],
            'memoryBackend': false,
          }),
        ),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('no non-empty "llmName"'),
          ),
        ),
      );
    });

    test('rejects non-string "observes"', () {
      expect(
        () => ModuleRecord.parse(
          jsonEncode(<String, Object?>{
            'tools': <Object?>[],
            'observes': <Object?>[1],
            'memoryBackend': false,
          }),
        ),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('"observes" must be a list of strings'),
          ),
        ),
      );
    });

    test('rejects a non-bool "memoryBackend"', () {
      expect(
        () => ModuleRecord.parse(
          jsonEncode(<String, Object?>{
            'tools': <Object?>[],
            'observes': <String>[],
            'memoryBackend': 'yes',
          }),
        ),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('"memoryBackend" must be a bool'),
          ),
        ),
      );
    });
  });

  group('moduleManifest', () {
    test('merges the static declaration and the record', () {
      final Map<String, Object?> manifest = moduleManifest(
        declaration: _declaration(
          permissions: <String>['net:api.open-meteo.com', 'host.shell'],
          provides: ExtensionDeclarationProvides(
            triggers: <String>['cron'],
            channels: <String>['cli'],
            context: <String>['weather'],
            skills: <String>['forecast'],
          ),
        ),
        version: '0.3.0',
        contract: '0.8.0',
        recorded: _record(observes: <String>['runs'], memoryBackend: true),
        sdk: '3.14.1',
        target: 'linux-x64',
      );

      expect(manifest, <String, Object?>{
        'id': 'weather',
        'version': '0.3.0',
        'contract': '0.8.0',
        'sdk': '3.14.1',
        'target': 'linux-x64',
        'provides': <String, Object?>{
          'tools': <String>['forecast'],
          'triggers': <String>['cron'],
          'channels': <String>['cli'],
          'context': <String>['weather'],
          'memory_backend': true,
          'skills': <String>['forecast'],
        },
        'permissions': <String>['net:api.open-meteo.com', 'host.shell'],
        'observes': <String>['runs'],
      });
      expect(manifest.containsKey('sha256'), isFalse);
      expect(manifest.containsKey('key_id'), isFalse);
      expect(manifest.containsKey('signature'), isFalse);
    });

    test('leaves undeclared provides lists empty', () {
      final Map<String, Object?> manifest = moduleManifest(
        declaration: _declaration(),
        version: '0.1.0',
        contract: '0.8.0',
        recorded: _record(observes: <String>['runs']),
        sdk: '3.14.1',
        target: 'linux-x64',
      );

      expect(manifest['provides'], <String, Object?>{
        'tools': <String>['forecast'],
        'triggers': <String>[],
        'channels': <String>[],
        'context': <String>[],
        'memory_backend': false,
        'skills': <String>[],
      });
      expect(manifest['observes'], <String>['runs']);
    });
  });

  group('validateModuleSet', () {
    test('accepts a matching declaration and record', () {
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(
            provides: ExtensionDeclarationProvides(tools: <String>['forecast']),
          ),
        ]),
        returnsNormally,
      );
    });

    test('compares static tools order-insensitively', () {
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(
            provides: ExtensionDeclarationProvides(
              tools: <String>['alert', 'forecast'],
            ),
            recorded: _record(
              tools: <RecordedTool>[
                (name: 'forecast', llmName: 'weather__forecast'),
                (name: 'alert', llmName: 'weather__alert'),
              ],
            ),
          ),
        ]),
        returnsNormally,
      );
    });

    test('rejects a duplicate id', () {
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(),
          _entry(
            recorded: _record(
              tools: <RecordedTool>[
                (name: 'tomorrow', llmName: 'weather__tomorrow'),
              ],
            ),
          ),
        ]),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('duplicate extension id "weather"'),
          ),
        ),
      );
    });

    test('rejects a mismatched llmName', () {
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(
            recorded: _record(
              tools: <RecordedTool>[
                (name: 'forecast', llmName: 'other__forecast'),
              ],
            ),
          ),
        ]),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('recorded llmName "other__forecast"'),
              contains('expected "weather__forecast"'),
            ),
          ),
        ),
      );
    });

    test('rejects a derived tool name longer than 48 characters', () {
      final String longName = 'a' * 40;
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(
            recorded: _record(
              tools: <RecordedTool>[
                (name: longName, llmName: 'weather__$longName'),
              ],
            ),
          ),
        ]),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('does not match'),
          ),
        ),
      );
      expect('weather__$longName'.length, 49);
    });

    test('rejects a permission the host API does not check', () {
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(permissions: <String>['host.fs:']),
        ]),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('permission "host.fs:"'),
          ),
        ),
      );
    });

    test('rejects static tools that differ from the record', () {
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(
            provides: ExtensionDeclarationProvides(
              tools: <String>['forecast', 'alert'],
            ),
          ),
        ]),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('provides.tools'),
          ),
        ),
      );
    });

    test('rejects a static memory_backend that differs from the record', () {
      expect(
        () => validateModuleSet(<ModuleEntry>[
          _entry(provides: ExtensionDeclarationProvides(memoryBackend: true)),
        ]),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('provides.memory_backend true'),
          ),
        ),
      );
    });
  });

  group('WorkspacePackages.versionOf', () {
    test('reads versions from the same scan as the names', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'workspace_versions_',
      );
      addTearDown(() => root.delete(recursive: true));
      _writePubspec(
        root,
        'packages/alpha',
        'name: alteri_one_alpha\nversion: 1.2.3\n',
      );
      _writePubspec(
        root,
        'packages/beta',
        'name: alteri_one_beta\nversion: "0.4.0"\n',
      );
      _writePubspec(
        root,
        'build/ignored',
        'name: alteri_one_ignored\nversion: 9.9.9\n',
      );

      final WorkspacePackages workspace = WorkspacePackages.scan(root.path);

      expect(workspace.versionOf('alteri_one_alpha'), '1.2.3');
      expect(workspace.versionOf('alteri_one_beta'), '0.4.0');
      expect(workspace.versionOf('alteri_one_ignored'), isNull);
      expect(workspace.versionOf('alteri_one_missing'), isNull);
      expect(
        workspace.relativeDir('alteri_one_alpha', root.path),
        'packages/alpha',
      );
    });
  });
}

void _writePubspec(Directory root, String packageDir, String contents) {
  final Directory dir = Directory('${root.path}/$packageDir');
  dir.createSync(recursive: true);
  File('${dir.path}/pubspec.yaml').writeAsStringSync(contents);
}

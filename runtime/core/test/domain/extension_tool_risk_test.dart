// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:alteri_one_contracts/alteri_one_contracts.dart';
import 'package:alteri_one_core/alteri_one_core.dart';
import 'package:test/test.dart';

ExtensionManifest _manifest(String id, {List<String> tools = const []}) =>
    ExtensionManifest(
      id: id,
      version: '1.0.0',
      contract: '2.0.0',
      sdk: '3.14.0',
      target: 'linux-x64',
      provides: ExtensionProvides(
        tools: tools,
        triggers: const [],
        channels: const [],
        context: const [],
        memoryBackend: false,
        skills: const [],
      ),
      permissions: const [],
      sha256: 'abc123',
      signature: 'deadbeef',
    );

void main() {
  group('declaredToolRisks', () {
    test('keys every provided tool as {extId}.{name}', () {
      final manifest = _manifest(
        'weather',
        tools: const ['forecast', 'history'],
      );

      expect(declaredToolRisks(manifest), {
        'weather.forecast': Risk.external,
        'weather.history': Risk.external,
      });
    });

    test('is empty when the manifest provides no tools', () {
      expect(declaredToolRisks(_manifest('weather')), isEmpty);
    });
  });
}

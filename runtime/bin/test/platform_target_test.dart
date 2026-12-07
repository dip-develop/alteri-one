// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Tests for the manifest platform facts (issue #222).
library;

import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:alteri_one_bin/src/build/platform_target.dart';
import 'package:alteri_one_core/alteri_one_core.dart' show BuildException;
import 'package:test/test.dart';

void main() {
  group('sdkVersion', () {
    test('keeps the first token of Platform.version', () {
      expect(
        sdkVersion(
          versionString:
              '3.14.1 (stable) (Wed Dec 2 10:00:00 2026 +0000) on "linux_x64"',
        ),
        '3.14.1',
      );
    });

    test('reads the running SDK by default', () {
      expect(sdkVersion(), matches(RegExp(r'^\d+\.\d+\.\d+')));
    });

    test('rejects an empty version string', () {
      expect(
        () => sdkVersion(versionString: '   '),
        throwsA(isA<BuildException>()),
      );
    });
  });

  group('targetTriple', () {
    test('maps each supported ABI', () {
      expect(targetTriple(osName: 'linux', abi: Abi.linuxX64), 'linux-x64');
      expect(targetTriple(osName: 'linux', abi: Abi.linuxArm64), 'linux-arm64');
      expect(targetTriple(osName: 'macos', abi: Abi.macosX64), 'macos-x64');
      expect(targetTriple(osName: 'macos', abi: Abi.macosArm64), 'macos-arm64');
      expect(
        targetTriple(osName: 'windows', abi: Abi.windowsX64),
        'windows-x64',
      );
      expect(
        targetTriple(osName: 'windows', abi: Abi.windowsArm64),
        'windows-arm64',
      );
    });

    test('rejects an unsupported ABI and names it', () {
      expect(
        () => targetTriple(osName: 'linux', abi: Abi.linuxArm),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('linux_arm'),
          ),
        ),
      );
    });

    test('rejects an OS and ABI pair that disagree', () {
      expect(
        () => targetTriple(osName: 'macos', abi: Abi.linuxX64),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            contains('does not match OS "macos"'),
          ),
        ),
      );
    });

    test('defaults to the current host', () {
      final String os = Platform.isMacOS
          ? 'macos'
          : Platform.isWindows
          ? 'windows'
          : 'linux';
      final String arch = switch (Abi.current()) {
        Abi.linuxArm64 || Abi.macosArm64 || Abi.windowsArm64 => 'arm64',
        _ => 'x64',
      };
      expect(targetTriple(), '$os-$arch');
    });
  });
}

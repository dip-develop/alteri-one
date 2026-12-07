// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The platform facts a signed module manifest records (docs/spec/
/// extensions.md, section 11.7; docs/security/signing.md).
///
/// A module only loads on the OS and architecture it was compiled for, so the
/// sidecar carries the exact Dart SDK version (`sdk`) and a triple (`target`,
/// for example `linux-x64`). Both fields are informational: the verifier
/// records them but does not compare them against the host. Both functions take
/// their input by parameter so a test is deterministic; the build calls them
/// with the host's own values.
library;

import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:alteri_one_core/alteri_one_core.dart' show BuildException;

/// The exact Dart SDK version, the first token of [Platform.version].
///
/// [versionString] is injectable for tests and defaults to
/// [Platform.version], for example `3.14.1 (stable) (...) on "linux_x64"`.
/// The manifest records the bare `3.14.1` so a verifier compares versions, not
/// build timestamps.
String sdkVersion({String? versionString}) {
  final String source = versionString ?? Platform.version;
  final String trimmed = source.trim();
  final String version = trimmed.split(RegExp(r'\s+')).first;
  if (version.isEmpty) {
    throw BuildException('cannot read the Dart SDK version from "$source"');
  }
  return version;
}

/// The module target triple, for example `linux-x64`.
///
/// [osName] and [abi] are injectable for tests and default to the host. The
/// six supported triples are `linux-x64`, `linux-arm64`, `macos-x64`,
/// `macos-arm64`, `windows-x64`, and `windows-arm64`; any other ABI raises
/// [BuildException] naming the raw ABI so the operator sees what was refused.
/// A pair whose OS and ABI disagree (for example `macos` with `windows_x64`)
/// also raises [BuildException]: that pair would describe a module no host can
/// load.
String targetTriple({String? osName, Abi? abi}) {
  final String os = osName ?? _osName();
  final Abi architecture = abi ?? Abi.current();
  final (String expectedOs, String arch) = switch (architecture) {
    Abi.linuxX64 => ('linux', 'x64'),
    Abi.linuxArm64 => ('linux', 'arm64'),
    Abi.macosX64 => ('macos', 'x64'),
    Abi.macosArm64 => ('macos', 'arm64'),
    Abi.windowsX64 => ('windows', 'x64'),
    Abi.windowsArm64 => ('windows', 'arm64'),
    _ => throw BuildException(
      'unsupported target ABI "$architecture"; the build supports '
      'linux_x64, linux_arm64, macos_x64, macos_arm64, windows_x64 and '
      'windows_arm64',
    ),
  };
  if (os != expectedOs) {
    throw BuildException('target ABI "$architecture" does not match OS "$os"');
  }
  return '$os-$arch';
}

String _osName() {
  if (Platform.isLinux) return 'linux';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  return Platform.operatingSystem;
}

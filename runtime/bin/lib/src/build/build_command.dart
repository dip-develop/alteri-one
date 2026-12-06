// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `alterione build` command: turns a `distribution.yaml` into a runnable
/// personal-build binary (docs/spec/extensions.md, section 11.7).
///
/// The command is a code generator and a subprocess orchestrator; it runs the
/// five steps of section 11.7 in order:
///   1. validate `distribution.yaml` against the schemantic schema;
///   2. generate `build/distributions/<name>/pubspec.yaml` and `bin/main.dart`
///      (the only place the built-in extensions and providers are named);
///   3. resolve dependencies with `dart pub get`;
///   4. compile with `dart build cli` (T11), falling back to `dart compile exe`;
///   5. compile and sign each `runtime` extension to `.aot` via `tools/signing`.
///
/// The build logic lives here, not in the thin `bin/alterione.dart` entry, and
/// `runtime/bin` never imports an extension package: the generated `main.dart`
/// is the only code that names them (arch rule, docs/spec/architecture.md §6).
/// `runtime/bin` may depend only on `core` and `cli`, so the few path helpers
/// it needs are local (`_join`, `_relative`, `_dirname`, `_basename`) instead
/// of `package:path`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:alteri_one_core/alteri_one_core.dart';

import 'codegen.dart';

/// Runs `alterione build <distributionDir>` and returns the process exit code.
///
/// The first positional argument is the path to the directory holding
/// `distribution.yaml` (for example `distributions/minimal`). [root] is the
/// directory the build reads the distribution from and writes under; it
/// defaults to the current working directory. [workspaceRoot] is the repository
/// the build scans for the local packages and resolves the signing key from; it
/// defaults to [root]. A test passes a temporary [root] for the output and the
/// real repository as [workspaceRoot] so the scan finds the workspace packages.
/// [out] and [err] are the standard streams. [compile] gates the compile step
/// (4) so a test can exercise the generate and validate steps without a full
/// AOT build; it defaults to true.
///
/// `--key-id <id>` sets the `key_id` written into every signed runtime
/// manifest. It defaults to [defaultSigningKeyId]; the signer requires it
/// because the id is part of the signed payload (docs/security/signing.md).
Future<int> runBuild(
  List<String> args, {
  required StringSink out,
  required StringSink err,
  String? root,
  String? workspaceRoot,
  bool compile = true,
}) async {
  final String? keyIdOption = _keyIdOption(args);
  if (keyIdOption != null && keyIdOption.isEmpty) {
    err.writeln('build: --key-id needs a non-empty value');
    err.writeln('usage: alterione build <distributionDir> [--key-id <id>]');
    return ExitCode.usage;
  }
  final String? distributionDir = _firstPositional(args);
  if (distributionDir == null) {
    err.writeln('build: a distribution directory is required');
    err.writeln('usage: alterione build <distributionDir> [--key-id <id>]');
    return ExitCode.usage;
  }
  final String keyId = keyIdOption ?? defaultSigningKeyId;
  final String rootDir = root ?? Directory.current.path;
  final String scanRoot = workspaceRoot ?? rootDir;
  final File yamlFile = File(
    _join(rootDir, distributionDir, 'distribution.yaml'),
  );
  if (!yamlFile.existsSync()) {
    err.writeln('build: no distribution.yaml at ${yamlFile.path}');
    return ExitCode.configuration;
  }

  final Distribution distribution;
  try {
    distribution = await loadDistribution(yamlFile.readAsStringSync());
  } on BuildException catch (error) {
    err.writeln('build: ${error.message}');
    return ExitCode.configuration;
  }

  final String name = distribution.name;
  final Directory buildDir = Directory(
    _join(rootDir, 'build', 'distributions', name),
  );
  out.writeln('build: $name (mode ${distribution.mode})');

  try {
    _generate(
      distribution: distribution,
      buildDir: buildDir,
      rootDir: scanRoot,
      out: out,
    );
    if (!compile) {
      out.writeln('build: generated ${buildDir.path} (compile skipped)');
      return ExitCode.success;
    }
    await _resolve(buildDir: buildDir, out: out, err: err);
    await _compile(buildDir: buildDir, out: out, err: err);
    await _signRuntimeExtensions(
      distribution: distribution,
      rootDir: scanRoot,
      buildDir: buildDir,
      keyId: keyId,
      out: out,
      err: err,
    );
  } on BuildException catch (error) {
    err.writeln('build: ${error.message}');
    return ExitCode.failure;
  }

  out.writeln('build: $name complete');
  return ExitCode.success;
}

/// Step 2: writes the generated package.
void _generate({
  required Distribution distribution,
  required Directory buildDir,
  required String rootDir,
  required StringSink out,
}) {
  final WorkspacePackages workspace = WorkspacePackages.scan(rootDir);
  final List<LocalPackage> dependencies = <LocalPackage>[];
  final List<BuiltInExtension> builtIn = <BuiltInExtension>[];
  final List<Provider> providers = <Provider>[];

  for (final ProviderSpec spec in distribution.providers) {
    final String dir = workspace.relativeDir(spec.package, buildDir.path);
    dependencies.add(LocalPackage(spec.package, dir));
    providers.add(Provider(spec.package, _providerClass(spec.package)));
  }
  for (final ExtensionSpec spec in distribution.extensions) {
    if (spec.load != 'built_in') continue;
    final String dir = workspace.relativeDir(spec.package, buildDir.path);
    dependencies.add(LocalPackage(spec.package, dir));
    builtIn.add(BuiltInExtension(spec.package, _extensionClass(spec.package)));
  }

  final List<LocalPackage> overrides = workspace.allPackages(
    buildDir.path,
    exclude: dependencies.map((dep) => dep.name).toSet(),
  );

  final String binDir = workspace.relativeDir('alteri_one_bin', buildDir.path);
  _write(
    _join(buildDir.path, 'pubspec.yaml'),
    generatePubspec(
      name: distribution.name,
      binDir: binDir,
      dependencies: dependencies,
      overrides: overrides,
    ),
  );
  _write(
    _join(buildDir.path, 'bin', 'main.dart'),
    generateMain(builtInExtensions: builtIn, providers: providers),
  );
  out.writeln('build: generated package at ${buildDir.path}');
}

/// Step 3: resolves dependencies with `dart pub get`.
Future<void> _resolve({
  required Directory buildDir,
  required StringSink out,
  required StringSink err,
}) async {
  out.writeln('build: resolving dependencies (dart pub get)');
  final result = await _run('dart', <String>['pub', 'get'], buildDir.path);
  if (result.exitCode != 0) {
    err
      ..writeln('build: dart pub get failed (exit ${result.exitCode})')
      ..writeln(result.stderr);
    throw const BuildException(
      'dependency resolution failed; a version conflict between built-in '
      'packages is reported above',
    );
  }
}

/// Step 4: compiles the binary (T11).
Future<void> _compile({
  required Directory buildDir,
  required StringSink out,
  required StringSink err,
}) async {
  const String entry = 'bin/main.dart';
  final os = _osName();
  out.writeln('build: compiling for $os (dart build cli)');
  final buildResult = await _run('dart', <String>[
    'build',
    'cli',
    '-t',
    entry,
  ], buildDir.path);
  if (buildResult.exitCode == 0) {
    out.writeln('build: dart build cli produced ${buildDir.path}/build');
    return;
  }
  out.writeln(
    'build: dart build cli unavailable (exit ${buildResult.exitCode}); '
    'falling back to dart compile exe',
  );
  final compileResult = await _run('dart', <String>[
    'compile',
    'exe',
    entry,
    '-o',
    'build/alterione',
  ], buildDir.path);
  if (compileResult.exitCode != 0) {
    err
      ..writeln(
        'build: dart compile exe failed (exit ${compileResult.exitCode})',
      )
      ..writeln(compileResult.stderr);
    throw BuildException(
      'compilation failed on $os; dart build cli and the dart compile exe '
      'fallback both failed (T11)',
    );
  }
  out.writeln('build: dart compile exe produced build/alterione');
}

/// The default `key_id` `alterione build` writes into a signed manifest.
const String defaultSigningKeyId = 'owner';

/// The argument vector `alterione build` passes to `tools/signing sign`.
///
/// The signer requires `--key-id` because the id is written into the manifest
/// before signing and is therefore part of the signed payload
/// (docs/security/signing.md).
List<String> signingArguments({
  required String manifestPath,
  required String keyPath,
  required String keyId,
}) => <String>[
  'run',
  'alteri_one_signing:bin/signing.dart',
  'sign',
  '--manifest',
  manifestPath,
  '--key-id',
  keyId,
  '--key',
  keyPath,
];

/// Step 5: compiles and signs each `runtime` extension to `.aot`.
Future<void> _signRuntimeExtensions({
  required Distribution distribution,
  required String rootDir,
  required Directory buildDir,
  required String keyId,
  required StringSink out,
  required StringSink err,
}) async {
  final runtimeExtensions = distribution.extensions
      .where((extension) => extension.load == 'runtime')
      .toList();
  if (runtimeExtensions.isEmpty) {
    return;
  }
  final String keyPath = _signingKeyPath(rootDir);
  if (!File(keyPath).existsSync()) {
    throw BuildException(
      'no signing key at $keyPath; run '
      '"dart run alteri_one_signing:bin/signing.dart keygen" first',
    );
  }
  for (final ExtensionSpec extension in runtimeExtensions) {
    out.writeln(
      'build: signing runtime extension ${extension.package} '
      '(key id $keyId)',
    );
    final String manifestPath = _join(
      buildDir.path,
      '${extension.package}.aot.json',
    );
    final result = await _run(
      'dart',
      signingArguments(
        manifestPath: manifestPath,
        keyPath: keyPath,
        keyId: keyId,
      ),
      rootDir,
    );
    if (result.exitCode != 0) {
      err.writeln(result.stderr);
      throw BuildException(
        'signing ${extension.package} failed (exit ${result.exitCode})',
      );
    }
    _assertManifestKeyId(manifestPath, keyId);
  }
}

/// Asserts the signer wrote [keyId] into the manifest it just signed.
///
/// A signer that skipped `key_id` would leave a manifest the verifier rejects
/// as `missingKeyId`, so the build fails here instead of producing an
/// unloadable extension.
void _assertManifestKeyId(String manifestPath, String keyId) {
  final Object? decoded;
  try {
    decoded = jsonDecode(File(manifestPath).readAsStringSync());
  } on FormatException catch (error) {
    throw BuildException(
      'signed manifest $manifestPath is not valid JSON: ${error.message}',
    );
  } on FileSystemException catch (error) {
    throw BuildException('cannot read signed manifest: ${error.message}');
  }
  final Object? written = decoded is Map ? decoded['key_id'] : null;
  if (written != keyId) {
    throw BuildException(
      'signed manifest $manifestPath carries key_id "$written", expected '
      '"$keyId"',
    );
  }
}

/// The first positional argument, skipping `--key-id` and its value.
///
/// The value is skipped only when it is present and is not itself a flag, so a
/// bare `--key-id` reaches the missing-value check instead of swallowing the
/// distribution directory.
String? _firstPositional(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--key-id') {
      if (i + 1 < args.length && !args[i + 1].startsWith('-')) {
        i++;
      }
      continue;
    }
    if (arg.startsWith('-')) continue;
    return arg;
  }
  return null;
}

/// The `--key-id` value, `''` when the flag has no value, or `null` when absent.
String? _keyIdOption(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--key-id') {
      return i + 1 < args.length ? args[i + 1] : '';
    }
    if (arg.startsWith('--key-id=')) {
      return arg.substring('--key-id='.length);
    }
  }
  return null;
}

void _write(String path, String contents) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(contents);
}

Future<ProcessResult> _run(
  String executable,
  List<String> args,
  String workingDirectory,
) => Process.run(executable, args, workingDirectory: workingDirectory);

String _osName() {
  if (Platform.isLinux) return 'linux';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  return 'unknown';
}

String _signingKeyPath(String rootDir) {
  final home = Platform.environment['ALTERIONE_HOME'];
  final base = (home != null && home.isNotEmpty)
      ? home
      : (Platform.environment['HOME'] ?? rootDir);
  final trimmed = base.endsWith('/')
      ? base.substring(0, base.length - 1)
      : base;
  return '$trimmed/.config/alterione/signing.key';
}

/// Derives the provider entry class from its package name.
///
/// `alteri_one_provider_llama_cpp` -> `LlamaCppProvider`. The convention is the
/// inverse of the package naming: drop the `alteri_one_provider_` prefix,
/// PascalCase the rest, and append `Provider`.
String _providerClass(String package) =>
    '${_pascal(package, 'alteri_one_provider_')}Provider';

/// Derives the extension entry class from its package name.
///
/// `alteri_one_ext_weather` -> `WeatherExtension`. The convention drops the
/// `alteri_one_ext_` prefix, PascalCases the rest, and appends `Extension`.
String _extensionClass(String package) =>
    '${_pascal(package, 'alteri_one_ext_')}Extension';

String _pascal(String package, String prefix) {
  final rest = package.startsWith(prefix)
      ? package.substring(prefix.length)
      : package;
  final buffer = StringBuffer();
  for (final part in rest.split('_')) {
    if (part.isEmpty) continue;
    buffer.write(part[0].toUpperCase());
    buffer.write(part.substring(1));
  }
  return buffer.toString();
}

/// Joins [parts] with the platform separator.
String _join(String a, String b, [String? c, String? d]) {
  final sep = Platform.pathSeparator;
  final buffer = StringBuffer(a);
  for (final part in [b, c, d]) {
    if (part == null) continue;
    if (buffer.isNotEmpty && !buffer.toString().endsWith(sep)) {
      buffer.write(sep);
    }
    buffer.write(part);
  }
  return buffer.toString();
}

/// The path of [target] relative to [from], both absolute or both relative.
///
/// A small subset of `package:path`'s `relative`, enough for the build: both
/// paths are split on the platform separator, the common prefix is dropped, and
/// the remainder of [from] becomes `..` segments.
String _relative(String target, String from) {
  final sep = Platform.pathSeparator;
  final targetParts = _split(target, sep);
  final fromParts = _split(from, sep);
  var common = 0;
  while (common < targetParts.length &&
      common < fromParts.length &&
      targetParts[common] == fromParts[common]) {
    common++;
  }
  final result = <String>[
    for (var i = common; i < fromParts.length; i++) '..',
    ...targetParts.sublist(common),
  ];
  return result.isEmpty ? '.' : result.join(sep);
}

List<String> _split(String path, String sep) {
  final normalized = path.replaceAll('/', sep).replaceAll('\\', sep);
  return normalized
      .split(sep)
      .where((part) => part.isNotEmpty && part != '.')
      .toList();
}

String _dirname(String path) {
  final sep = Platform.pathSeparator;
  final trimmed = path.endsWith(sep)
      ? path.substring(0, path.length - 1)
      : path;
  final idx = trimmed.lastIndexOf(sep);
  return idx < 0 ? '.' : trimmed.substring(0, idx);
}

String _basename(String path) {
  final sep = Platform.pathSeparator;
  final trimmed = path.endsWith(sep)
      ? path.substring(0, path.length - 1)
      : path;
  final idx = trimmed.lastIndexOf(sep);
  return idx < 0 ? trimmed : trimmed.substring(idx + 1);
}

/// The workspace packages by name, scanned from the repository `pubspec.yaml`
/// files (docs/spec/architecture.md, section 5.1).
///
/// The build needs a path override for every unpublished workspace package the
/// generated package depends on transitively; scanning the pubspecs keeps the
/// override set correct without a hand-maintained list.
final class WorkspacePackages {
  /// Creates an empty scan.
  new _(this._byName);

  final Map<String, String> _byName;

  /// Scans every `pubspec.yaml` under [root] (skipping `build/` and
  /// `.dart_tool/`) and indexes each package by its `name:`.
  factory scan(String root) {
    final byName = <String, String>{};
    for (final entity in Directory(
      root,
    ).listSync(recursive: true, followLinks: false)) {
      if (entity is! File || _basename(entity.path) != 'pubspec.yaml') continue;
      final segments = _split(entity.path, Platform.pathSeparator);
      if (segments.contains('build') || segments.contains('.dart_tool')) {
        continue;
      }
      final name = _readName(entity);
      if (name != null) byName[name] = _dirname(entity.path);
    }
    return WorkspacePackages._(byName);
  }

  /// The path of [package] relative to [fromDir], or a clear error when the
  /// package is not part of the workspace.
  String relativeDir(String package, String fromDir) {
    final dir = _byName[package];
    if (dir == null) {
      throw BuildException(
        'package "$package" is not part of the workspace; the build can only '
        'compile packages in this repository',
      );
    }
    return _relative(dir, fromDir);
  }

  /// Every runtime-relevant workspace package except [exclude], as path
  /// overrides relative to [fromDir].
  ///
  /// Only `packages/`, `providers/`, `extensions/`, and `runtime/` can appear
  /// in a build's transitive graph; `clients/`, `tools/`, and `e2e` are never
  /// linked into a personal build (the Flutter app would drag in the SDK), so
  /// they are skipped.
  List<LocalPackage> allPackages(
    String fromDir, {
    Set<String> exclude = const {},
  }) {
    final result = <LocalPackage>[];
    for (final MapEntry(key: name, value: dir) in _byName.entries) {
      if (exclude.contains(name)) continue;
      if (!_isRuntimeTree(dir)) continue;
      result.add(LocalPackage(name, _relative(dir, fromDir)));
    }
    result.sort((a, b) => a.name.compareTo(b.name));
    return result;
  }

  static bool _isRuntimeTree(String dir) {
    final parts = _split(dir, Platform.pathSeparator);
    return parts.contains('packages') ||
        parts.contains('providers') ||
        parts.contains('extensions') ||
        parts.contains('runtime');
  }

  static String? _readName(File pubspec) {
    for (final line in pubspec.readAsStringSync().split('\n')) {
      if (line.startsWith('name:')) {
        return line.substring('name:'.length).trim();
      }
    }
    return null;
  }
}

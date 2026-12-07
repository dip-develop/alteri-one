// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The `alterione build` command: turns a `distribution.yaml` into a runnable
/// personal-build binary (docs/spec/extensions.md, section 11.7).
///
/// The command is a code generator and a subprocess orchestrator; it runs the
/// five steps of section 11.7 in order:
///   1. validate `distribution.yaml` against the schemantic schema;
///   2. generate `build/distributions/<name>/pubspec.yaml` and `bin/main.dart`
///      (the only place the built-in extensions and providers are named), plus
///      one module package per `runtime` extension;
///   3. resolve dependencies with `dart pub get`;
///   4. compile the bundle with `dart build cli` (T11), falling back to
///      `dart compile exe`;
///   5. compile each `runtime` extension to an AOT module and write its signed
///      sidecar with `tools/signing`.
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
import 'module_codegen.dart';
import 'module_manifest.dart';
import 'platform_target.dart';

/// The usage line `alterione build` prints with every argument error.
const String _usage =
    'usage: alterione build <distributionDir> [--key-id <id>] [--install]';

/// Runs `alterione build <distributionDir>` and returns the process exit code.
///
/// The first positional argument is the path to the directory holding
/// `distribution.yaml` (for example `distributions/minimal`). [root] is the
/// directory the build reads the distribution from and writes under; it
/// defaults to the current working directory. [workspaceRoot] is the repository
/// the build scans for the local packages and resolves the extension
/// declarations from; it defaults to [root]. A test passes a temporary [root]
/// for the output and the real repository as [workspaceRoot] so the scan finds
/// the workspace packages. [environment] is the environment [HomePaths] reads
/// for `<config>/signing.key` and `<config>/trust.yaml`; it defaults to the
/// process environment. [out] and [err] are the standard streams. [compile]
/// gates the compile step (4) so a test can exercise the generate and validate
/// steps without a full AOT build; it defaults to true.
///
/// `--key-id <id>` sets the `key_id` written into every signed runtime
/// manifest and is required as soon as the distribution has a `load: runtime`
/// extension: the id selects the trust anchor key and is part of the signed
/// payload (docs/security/signing.md). `--install` copies the signed pairs the
/// build staged to `<data>/extensions` after every module succeeded; without it
/// the data directory is left untouched, and a build with no runtime modules
/// installs nothing.
Future<int> runBuild(
  List<String> args, {
  required StringSink out,
  required StringSink err,
  String? root,
  String? workspaceRoot,
  Map<String, String>? environment,
  bool compile = true,
}) async {
  final String? installProblem = _installValueProblem(args);
  if (installProblem != null) {
    err
      ..writeln(installProblem)
      ..writeln(_usage);
    return ExitCode.usage;
  }
  final bool install = _installOption(args);
  final String? keyIdOption = _keyIdOption(args);
  if (keyIdOption != null && keyIdOption.isEmpty) {
    err
      ..writeln('build: --key-id needs a non-empty value')
      ..writeln(_usage);
    return ExitCode.usage;
  }
  final String? distributionDir = _firstPositional(args);
  if (distributionDir == null) {
    err
      ..writeln('build: a distribution directory is required')
      ..writeln(_usage);
    return ExitCode.usage;
  }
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

  final bool hasRuntime = distribution.extensions.any(
    (extension) => extension.load == 'runtime',
  );
  if (hasRuntime && keyIdOption == null) {
    err
      ..writeln(
        'build: --key-id is required when the distribution has a load: '
        'runtime extension',
      )
      ..writeln(_usage);
    return ExitCode.usage;
  }

  final String name = distribution.name;
  final Directory buildDir = Directory(
    _join(rootDir, 'build', 'distributions', name),
  );
  // This build owns the staging directory: clear a previous run's signed pairs
  // before anything is generated, so a distribution that no longer produces a
  // module (or produces a different set) cannot install a stale pair that still
  // verifies against the trust anchor.
  final Directory extensionsStaging = Directory(
    _join(buildDir.path, 'extensions'),
  );
  if (extensionsStaging.existsSync()) {
    extensionsStaging.deleteSync(recursive: true);
  }
  out.writeln('build: $name (mode ${distribution.mode})');

  var builtModules = false;
  WorkspacePackages? workspace;
  try {
    final generated = await _generate(
      distribution: distribution,
      buildDir: buildDir,
      rootDir: scanRoot,
      out: out,
    );
    workspace = generated.workspace;
    if (!compile) {
      out.writeln('build: generated ${buildDir.path} (compile skipped)');
      return ExitCode.success;
    }
    await _resolve(buildDir: buildDir, out: out, err: err);
    await _compile(buildDir: buildDir, out: out, err: err);
    final String? keyId = keyIdOption;
    if (keyId != null) {
      await _buildRuntimeModules(
        modules: generated.modules,
        workspace: generated.workspace,
        environment: environment,
        keyId: keyId,
        buildDir: buildDir,
        rootDir: scanRoot,
        out: out,
        err: err,
      );
      builtModules = generated.modules.isNotEmpty;
    }
  } on _ConfigurationBuildException catch (error) {
    err.writeln('build: ${error.message}');
    return ExitCode.configuration;
  } on BuildException catch (error) {
    err.writeln('build: ${error.message}');
    return ExitCode.failure;
  }

  out.writeln('build: $name complete');
  if (install && !builtModules) {
    // Nothing was staged for this build: installing would only pick up a stale
    // pair, so skip the copy (and the trust/signing lookup it needs).
    out.writeln('build: no runtime modules to install');
  } else if (install) {
    // Only reached after every step above succeeded, so a failed build never
    // installs a partial or unverified pair.
    try {
      final HomePaths paths;
      try {
        paths = HomePaths.fromEnvironment(environment: environment);
      } on StateError catch (error) {
        throw _ConfigurationBuildException(error.message);
      }
      final String trustPath = _join(paths.config, 'trust.yaml');
      final WorkspacePackages scanned = workspace;
      await installStagedPairs(
        stagingDir: _join(buildDir.path, 'extensions'),
        dataExtensionsDir: _join(paths.data, 'extensions'),
        configDir: paths.config,
        trustPath: trustPath,
        // The verifier is the same signing CLI the build used, resolved from
        // the scan so the check matches the signer exactly.
        verify: (sidecar) => _verifySignedSidecar(
          signerScript: _join(
            scanned.dirOf('alteri_one_signing'),
            'bin',
            'signing.dart',
          ),
          sidecarPath: sidecar,
          trustPath: trustPath,
          workingDirectory: rootDir,
        ),
        out: out,
      );
    } on _ConfigurationBuildException catch (error) {
      err.writeln('build: ${error.message}');
      return ExitCode.configuration;
    } on BuildException catch (error) {
      err.writeln('build: ${error.message}');
      return ExitCode.failure;
    }
  }
  return ExitCode.success;
}

/// The result of step 2: the scanned workspace and the runtime modules it
/// generated, so step 5 reuses the scan instead of walking the tree again.
typedef _GeneratedBuild = ({
  WorkspacePackages workspace,
  List<_RuntimeModule> modules,
});

/// Step 2: writes the generated package and one module package per runtime
/// extension.
Future<_GeneratedBuild> _generate({
  required Distribution distribution,
  required Directory buildDir,
  required String rootDir,
  required StringSink out,
}) async {
  final WorkspacePackages workspace = WorkspacePackages.scan(rootDir);
  final List<LocalPackage> dependencies = <LocalPackage>[];
  final List<BuiltInExtension> builtIn = <BuiltInExtension>[];
  final List<Provider> providers = <Provider>[];
  final List<_RuntimeModule> modules = <_RuntimeModule>[];

  for (final ProviderSpec spec in distribution.providers) {
    final String dir = workspace.relativeDir(spec.package, buildDir.path);
    dependencies.add(LocalPackage(spec.package, dir));
    providers.add(Provider(spec.package, _providerClass(spec.package)));
  }
  for (final ExtensionSpec spec in distribution.extensions) {
    if (spec.load == 'built_in') {
      final String dir = workspace.relativeDir(spec.package, buildDir.path);
      dependencies.add(LocalPackage(spec.package, dir));
      builtIn.add(
        BuiltInExtension(spec.package, _extensionClass(spec.package)),
      );
    } else if (spec.load == 'runtime') {
      modules.add(
        await _generateModule(
          workspace: workspace,
          spec: spec,
          buildDir: buildDir,
        ),
      );
    }
  }

  final List<LocalPackage> overrides = workspace.allPackages(
    buildDir.path,
    exclude: dependencies.map((dep) => dep.name).toSet(),
  );

  final String binDir = workspace.relativeDir('alteri_one_bin', buildDir.path);
  _write(
    _join(buildDir.path, 'pubspec.yaml'),
    generatePubspec(
      name: _packageName(distribution.name),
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
  return (workspace: workspace, modules: modules);
}

/// Generates the module package of one `load: runtime` extension.
///
/// The extension's `extension.yaml` supplies the module id and the entry class,
/// so the directory is read from the workspace by the distribution's package
/// name. A missing declaration is a build error: without `entry` the generated
/// module cannot name the class whose `register` it records.
Future<_RuntimeModule> _generateModule({
  required WorkspacePackages workspace,
  required ExtensionSpec spec,
  required Directory buildDir,
}) async {
  final String packageDir = workspace.dirOf(spec.package);
  final File declarationFile = File(_join(packageDir, 'extension.yaml'));
  if (!declarationFile.existsSync()) {
    throw BuildException(
      'extension "${spec.package}" has no extension.yaml at '
      '${declarationFile.path}; a runtime module needs it for the id and the '
      'entry class',
    );
  }
  final ExtensionDeclaration declaration = await loadExtensionDeclaration(
    declarationFile.readAsStringSync(),
  );
  final String moduleDir = _join(buildDir.path, 'modules', declaration.id);
  final List<LocalPackage> dependencies = <LocalPackage>[
    LocalPackage(
      'alteri_one_contracts',
      workspace.relativeDir('alteri_one_contracts', moduleDir),
    ),
    LocalPackage(
      'alteri_one_sdk',
      workspace.relativeDir('alteri_one_sdk', moduleDir),
    ),
    LocalPackage(spec.package, workspace.relativeDir(spec.package, moduleDir)),
  ];
  _write(
    _join(moduleDir, 'pubspec.yaml'),
    generateModulePubspec(
      id: declaration.id,
      dependencies: dependencies,
      overrides: workspace.allPackages(moduleDir),
    ),
  );
  _write(
    _join(moduleDir, 'bin', 'main.dart'),
    generateModuleMain(package: spec.package, entryClass: declaration.entry),
  );
  _write(
    _join(moduleDir, 'tool', 'record.dart'),
    generateModuleRecord(package: spec.package, entryClass: declaration.entry),
  );
  return _RuntimeModule(
    spec: spec,
    declaration: declaration,
    directory: moduleDir,
  );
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
///
/// `dart build cli` writes a launcher in `build/bundle/bin/` plus the
/// application AOT snapshot as a shared library in `build/bundle/lib/`. Both
/// halves must ship together at that relative layout: the launcher resolves
/// `../lib/libdartaot<name>.so` from its own directory.
/// `docs/spikes/m11-step-1-build-cli-aot-host.md` proves this bundle hosts AOT
/// modules through `Isolate.spawnUri`; a runtime distribution therefore keeps
/// `dart build cli` instead of falling back to `dart compile exe`.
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
    '-o',
    'build',
  ], buildDir.path);
  if (buildResult.exitCode == 0) {
    out.writeln('build: bundle at build/bundle/bin/main (+ build/bundle/lib)');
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

/// The argument vector `alterione build` passes to the signing tool.
///
/// The signer hashes the module, sets `sha256` and `key_id`, signs the payload,
/// verifies the signature against the trust anchor, and writes [sidecarPath]
/// only when every check passes, so a failed sign leaves no sidecar behind.
/// [signerScript] is the `bin/signing.dart` path: `dart run <package>:<path>`
/// does not resolve in this workspace under plain `dart` (it tries to resolve
/// the Flutter member and fails), while running the file directly uses the
/// workspace package config.
List<String> moduleSigningArguments({
  required String signerScript,
  required String modulePath,
  required String specPath,
  required String keyId,
  required String keyPath,
  required String trustPath,
  required String sidecarPath,
}) => <String>[
  'run',
  signerScript,
  'build-module',
  '--module',
  modulePath,
  '--spec',
  specPath,
  '--key-id',
  keyId,
  '--key',
  keyPath,
  '--trust',
  trustPath,
  '--out',
  sidecarPath,
];

/// Step 5: compiles each runtime module and writes its signed sidecar pair.
///
/// Every module is resolved and recorded first; [validateModuleSet] then checks
/// the whole set against the rules the host enforces, before any module pays for
/// `dart compile aot-snapshot`. A failure deletes every artefact staged for
/// this run, so a partial build never leaves a `.aot` without its verified
/// `.aot.json`.
Future<void> _buildRuntimeModules({
  required List<_RuntimeModule> modules,
  required WorkspacePackages workspace,
  required Map<String, String>? environment,
  required String keyId,
  required Directory buildDir,
  required String rootDir,
  required StringSink out,
  required StringSink err,
}) async {
  if (modules.isEmpty) return;

  final HomePaths paths;
  try {
    paths = HomePaths.fromEnvironment(environment: environment);
  } on StateError catch (error) {
    throw _ConfigurationBuildException(error.message);
  }
  final String keyPath = _join(paths.config, 'signing.key');
  final String trustPath = _join(paths.config, 'trust.yaml');
  if (!File(keyPath).existsSync()) {
    throw _ConfigurationBuildException(
      'no signing key at $keyPath; run '
      '"dart run tools/signing/bin/signing.dart keygen" first',
    );
  }
  if (!File(trustPath).existsSync()) {
    throw _ConfigurationBuildException(
      'no trust anchor at $trustPath; add the signing public key under "keys:" '
      '(key_id and public_key) so the signer can verify what it writes',
    );
  }

  final String extensionsDir = _join(buildDir.path, 'extensions');
  Directory(extensionsDir).createSync(recursive: true);
  final String signerScript = _join(
    workspace.dirOf('alteri_one_signing'),
    'bin',
    'signing.dart',
  );
  final String sdk = sdkVersion();
  final String target = targetTriple();
  final String contract = _workspaceVersion(workspace, 'alteri_one_contracts');
  final Map<String, List<String>> staged = <String, List<String>>{};

  try {
    final Map<String, ModuleRecord> recorded = <String, ModuleRecord>{};
    for (final _RuntimeModule module in modules) {
      final String id = module.declaration.id;
      final String aotPath = _join(extensionsDir, '$id.aot');
      staged[id] = <String>[aotPath, '$aotPath.spec.json', '$aotPath.json'];
      out.writeln('build: building runtime extension $id (AOT module)');
      recorded[id] = await _recordModule(module: module, out: out, err: err);
    }

    // The set is validated after every module is recorded and before any is
    // compiled, so a duplicate id or a rejected name fails without paying for a
    // snapshot per module.
    validateModuleSet(<ModuleEntry>[
      for (final _RuntimeModule module in modules)
        ModuleEntry(
          declaration: module.declaration,
          recorded: recorded[module.declaration.id]!,
        ),
    ]);

    for (final _RuntimeModule module in modules) {
      final String id = module.declaration.id;
      final String aotPath = _join(extensionsDir, '$id.aot');
      final String specPath = '$aotPath.spec.json';
      final String sidecarPath = '$aotPath.json';
      await _compileModule(
        module: module,
        aotPath: aotPath,
        out: out,
        err: err,
      );
      final Map<String, Object?> manifest = moduleManifest(
        declaration: module.declaration,
        version: _workspaceVersion(workspace, module.spec.package),
        contract: contract,
        recorded: recorded[id]!,
        sdk: sdk,
        target: target,
      );
      _write(specPath, '${jsonEncode(manifest)}\n');
      out.writeln('build: signing runtime extension $id (key id $keyId)');
      final ProcessResult result = await _run(
        'dart',
        moduleSigningArguments(
          signerScript: signerScript,
          modulePath: aotPath,
          specPath: specPath,
          keyId: keyId,
          keyPath: keyPath,
          trustPath: trustPath,
          sidecarPath: sidecarPath,
        ),
        rootDir,
      );
      if (result.exitCode != 0) {
        err.writeln(result.stderr);
        final String message = 'signing $id failed (exit ${result.exitCode})';
        if (result.exitCode == ExitCode.configuration) {
          throw _ConfigurationBuildException(message);
        }
        throw BuildException(message);
      }
      _assertManifestKeyId(sidecarPath, keyId);
      File(specPath).deleteSync();
    }
  } on Object {
    for (final List<String> pathsForId in staged.values) {
      for (final String path in pathsForId) {
        final File file = File(path);
        if (file.existsSync()) file.deleteSync();
      }
    }
    rethrow;
  }
}

/// Copies the signed module pairs a build staged to `<data>/extensions`.
///
/// Each staged `<id>.aot.json` is verified before anything is copied, so a
/// single failure leaves the data directory untouched: the pairs are installed
/// all-or-nothing. [verify] is the seam a unit test uses; [runBuild] passes a
/// closure that runs the signing CLI's `verify`, and the default does the same
/// for a caller that stages inside the repository.
///
/// The module is copied before its sidecar, each through a dot-prefixed temp
/// file in the destination directory with the existing destination deleted
/// first: a crash never leaves a verifiable sidecar without its module, and the
/// replace works on Windows where `rename` onto an existing file fails.
///
/// The owner approval is never created here: the owner writes
/// `<config>/extensions/<id>.yaml` after reviewing what the extension declares.
Future<void> installStagedPairs({
  required String stagingDir,
  required String dataExtensionsDir,
  required String configDir,
  required String trustPath,
  Future<void> Function(String sidecarPath)? verify,
  StringSink? out,
}) async {
  final Directory staging = Directory(stagingDir);
  if (!staging.existsSync()) return;
  final List<File> sidecars =
      staging
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.aot.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (sidecars.isEmpty) return;

  final Future<void> Function(String sidecarPath) check =
      verify ??
      _verifyWithSigningCli(stagingDir: stagingDir, trustPath: trustPath);
  for (final File sidecar in sidecars) {
    final String id = _stagedModuleId(sidecar.path);
    try {
      await check(sidecar.path);
    } on Object catch (error) {
      final String detail = error is BuildException ? error.message : '$error';
      throw BuildException('install: $id failed verification: $detail');
    }
  }

  Directory(dataExtensionsDir).createSync(recursive: true);
  final StringSink sink = out ?? stdout;
  final String approvalDir = _join(configDir, 'extensions');
  for (final File sidecar in sidecars) {
    final String id = _stagedModuleId(sidecar.path);
    final String modulePath = sidecar.path.substring(
      0,
      sidecar.path.length - '.json'.length,
    );
    _copyAtomically(
      sourcePath: modulePath,
      destinationPath: _join(dataExtensionsDir, '$id.aot'),
      tempPath: _join(dataExtensionsDir, '.$id.aot.tmp'),
    );
    _copyAtomically(
      sourcePath: sidecar.path,
      destinationPath: _join(dataExtensionsDir, '$id.aot.json'),
      tempPath: _join(dataExtensionsDir, '.$id.aot.json.tmp'),
    );
    sink.writeln(
      'create ${_join(approvalDir, '$id.yaml')} to approve this extension',
    );
  }
}

/// The default [installStagedPairs] verifier: the signing CLI's `verify`.
///
/// `runBuild` injects a verifier built from the scanned workspace; this
/// fallback walks up from the staging directory and then the current directory
/// to find `tools/signing/bin/signing.dart`, so a direct caller that stages
/// inside the repository still gets the real signature and hash check.
Future<void> Function(String sidecarPath) _verifyWithSigningCli({
  required String stagingDir,
  required String trustPath,
}) {
  final String? root =
      _signingScriptRoot(stagingDir) ??
      _signingScriptRoot(Directory.current.path);
  return (sidecarPath) async {
    if (root == null) {
      throw const BuildException(
        'cannot find tools/signing/bin/signing.dart to verify the staged '
        'module; pass a verify function',
      );
    }
    await _verifySignedSidecar(
      signerScript: _join(
        _join(root, 'tools', 'signing'),
        'bin',
        'signing.dart',
      ),
      sidecarPath: sidecarPath,
      trustPath: trustPath,
      workingDirectory: root,
    );
  };
}

/// The repository root containing `tools/signing/bin/signing.dart`, walking up
/// from [path], or `null` when the tree is not a repository checkout.
String? _signingScriptRoot(String path) {
  Directory dir = Directory(path).absolute;
  for (var i = 0; i < 8; i++) {
    if (File(_join(_join(dir.path, 'tools', 'signing'), 'bin', 'signing.dart'))
        .existsSync()) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

/// Runs the signing CLI's `verify --manifest <sidecar> --trust <trustPath>`.
Future<void> _verifySignedSidecar({
  required String signerScript,
  required String sidecarPath,
  required String trustPath,
  required String workingDirectory,
}) async {
  final ProcessResult result = await _run('dart', <String>[
    'run',
    signerScript,
    'verify',
    '--manifest',
    sidecarPath,
    '--trust',
    trustPath,
  ], workingDirectory);
  if (result.exitCode != 0) {
    final String detail = (result.stderr as String).trim();
    throw BuildException(
      'verify exited ${result.exitCode}'
      '${detail.isEmpty ? '' : ': $detail'}',
    );
  }
}

/// The `<id>` of a staged `<id>.aot.json` file name.
String _stagedModuleId(String sidecarPath) {
  final String name = _basename(sidecarPath);
  return name.substring(0, name.length - '.aot.json'.length);
}

/// Copies [sourcePath] to [destinationPath] through [tempPath], replacing any
/// existing destination.
void _copyAtomically({
  required String sourcePath,
  required String destinationPath,
  required String tempPath,
}) {
  final File temp = File(tempPath);
  if (temp.existsSync()) temp.deleteSync();
  File(sourcePath).copySync(tempPath);
  final File destination = File(destinationPath);
  if (destination.existsSync()) destination.deleteSync();
  temp.renameSync(destinationPath);
}

/// Runs `dart pub get` and the recording harness for one module, returning what
/// its `register` recorded.
Future<ModuleRecord> _recordModule({
  required _RuntimeModule module,
  required StringSink out,
  required StringSink err,
}) async {
  final String id = module.declaration.id;
  out.writeln('build: resolving module dependencies $id (dart pub get)');
  final ProcessResult resolve = await _run('dart', <String>[
    'pub',
    'get',
  ], module.directory);
  if (resolve.exitCode != 0) {
    err
      ..writeln(
        'build: module $id: dart pub get failed (exit ${resolve.exitCode})',
      )
      ..writeln(resolve.stderr);
    throw BuildException(
      'module $id: dependency resolution failed; the extension package and '
      'the workspace packages must resolve together',
    );
  }

  out.writeln('build: recording what $id declares');
  final ProcessResult record = await _run('dart', <String>[
    'run',
    'tool/record.dart',
  ], module.directory);
  if (record.exitCode != 0) {
    err
      ..writeln('build: module $id: recording failed (exit ${record.exitCode})')
      ..writeln(record.stderr);
    throw BuildException(
      'module $id: the record step failed; register threw or the module does '
      'not compile',
    );
  }
  return ModuleRecord.parse(record.stdout as String);
}

/// Compiles one recorded module to an AOT snapshot at [aotPath].
Future<void> _compileModule({
  required _RuntimeModule module,
  required String aotPath,
  required StringSink out,
  required StringSink err,
}) async {
  final String id = module.declaration.id;
  out.writeln('build: compiling $id to an AOT snapshot');
  final ProcessResult compile = await _run('dart', <String>[
    'compile',
    'aot-snapshot',
    'bin/main.dart',
    '-o',
    aotPath,
  ], module.directory);
  if (compile.exitCode != 0) {
    err
      ..writeln(
        'build: module $id: dart compile aot-snapshot failed '
        '(exit ${compile.exitCode})',
      )
      ..writeln(compile.stderr);
    throw BuildException('module $id: AOT compilation failed');
  }
}

/// The `version:` of [package] from the workspace scan.
///
/// A runtime manifest records the version it was built from, so a package the
/// scan could not read is a build error rather than a silent `0.0.1`.
String _workspaceVersion(WorkspacePackages workspace, String package) {
  final String? version = workspace.versionOf(package);
  if (version == null) {
    throw BuildException(
      'cannot read the version of $package; a runtime module records it in its '
      'signed manifest, so the package must belong to the workspace',
    );
  }
  return version;
}

/// A build failure caused by the local configuration, not by the code:
/// `runBuild` maps it to [ExitCode.configuration].
final class _ConfigurationBuildException implements Exception {
  const new(this.message);
  final String message;
}

/// One generated runtime module: its declaration, its distribution entry, and
/// the directory the module package was generated into.
final class _RuntimeModule {
  const new({
    required this.spec,
    required this.declaration,
    required this.directory,
  });

  final ExtensionSpec spec;
  final ExtensionDeclaration declaration;
  final String directory;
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
///
/// A value that starts with `-` is never a key id: `build --key-id --install`
/// must not silently use the next flag as the id, so it reaches the
/// missing-value check instead.
String? _keyIdOption(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--key-id') {
      if (i + 1 < args.length && !args[i + 1].startsWith('-')) {
        return args[i + 1];
      }
      return '';
    }
    if (arg.startsWith('--key-id=')) {
      final String value = arg.substring('--key-id='.length);
      return value.startsWith('-') ? '' : value;
    }
  }
  return null;
}

/// Whether `--install` is present. It is a boolean: it copies the verified
/// signed pairs a successful build staged to `<data>/extensions`.
bool _installOption(List<String> args) => args.contains('--install');

/// The error for a `--install` that carries a value, or `null` when it is a
/// bare boolean.
///
/// `_firstPositional` does not skip a value after `--install`, so a
/// space-separated token is a value too: write the distribution directory
/// before the flag.
String? _installValueProblem(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg.startsWith('--install=')) {
      final String value = arg.substring('--install='.length);
      if (value.isEmpty) return null;
      return 'build: --install does not take a value (got "$value")';
    }
    if (arg == '--install' &&
        i + 1 < args.length &&
        !args[i + 1].startsWith('-')) {
      return 'build: --install does not take a value (got "${args[i + 1]}"); '
          'write the distribution directory before the flag';
    }
  }
  return null;
}

/// The distribution name as a valid pub package identifier: lowercased and
/// with every character outside `[a-z0-9_]` replaced by `_`.
///
/// A distribution name may carry `-` (for example `runtime-weather`), which is
/// legal in a directory but not in the generated `name:`.
String _packageName(String name) =>
    name.toLowerCase().replaceAll(RegExp('[^a-z0-9_]'), '_');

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
  /// Creates a scan from the indexed names and versions.
  new _(this._byName, this._versions);

  final Map<String, String> _byName;
  final Map<String, String> _versions;

  /// Scans every `pubspec.yaml` under [root] (skipping `build/` and
  /// `.dart_tool/`) and indexes each package by its `name:`, recording its
  /// `version:` from the same pass.
  factory scan(String root) {
    final byName = <String, String>{};
    final versions = <String, String>{};
    for (final entity in Directory(
      root,
    ).listSync(recursive: true, followLinks: false)) {
      if (entity is! File || _basename(entity.path) != 'pubspec.yaml') continue;
      final segments = _split(entity.path, Platform.pathSeparator);
      if (segments.contains('build') || segments.contains('.dart_tool')) {
        continue;
      }
      final identity = _readIdentity(entity);
      if (identity == null) continue;
      byName[identity.name] = _dirname(entity.path);
      final version = identity.version;
      if (version != null) versions[identity.name] = version;
    }
    return WorkspacePackages._(byName, versions);
  }

  /// The `version:` of [package] from the same scan as [relativeDir], or
  /// `null` when the package is not in the workspace or omits `version:`.
  String? versionOf(String package) => _versions[package];

  /// The scanned directory of [package], or a clear error when the package is
  /// not part of the workspace.
  String dirOf(String package) {
    final dir = _byName[package];
    if (dir == null) {
      throw BuildException(
        'package "$package" is not part of the workspace; the build can only '
        'compile packages in this repository',
      );
    }
    return dir;
  }

  /// The path of [package] relative to [fromDir], or a clear error when the
  /// package is not part of the workspace.
  String relativeDir(String package, String fromDir) =>
      _relative(dirOf(package), fromDir);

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

  static ({String name, String? version})? _readIdentity(File pubspec) {
    String? name;
    String? version;
    for (final line in pubspec.readAsStringSync().split('\n')) {
      if (name == null && line.startsWith('name:')) {
        name = _yamlScalar(line, 'name:');
      } else if (version == null && line.startsWith('version:')) {
        version = _yamlScalar(line, 'version:');
      }
    }
    if (name == null) return null;
    return (name: name, version: version);
  }

  /// The scalar after [prefix] on [line], with surrounding quotes removed.
  static String? _yamlScalar(String line, String prefix) {
    var value = line.substring(prefix.length).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1);
    }
    return value.isEmpty ? null : value;
  }
}

// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Smoke tests for the `alterione build` command (docs/plan/M5.md Step 13):
/// the generate and validate steps run without a toolchain, and the full
/// compile (steps 3–5) is gated behind `ALTERIONE_BUILD_COMPILE` so the default
/// test run stays fast.
///
/// The build writes under a temporary root, never the developer's tree; the
/// workspace packages are scanned from the real repository (the package's own
/// directory), and the optional compile uses the real `dart` on PATH (T11:
/// `dart build cli` on Linux, the `dart compile exe` fallback elsewhere).
library;

import 'dart:convert';
import 'dart:io';

import 'package:alteri_one_bin/src/build/build_command.dart';
import 'package:alteri_one_cli/alteri_one_cli.dart';
import 'package:alteri_one_core/alteri_one_core.dart' show BuildException;
import 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';
import 'package:test/test.dart';

/// The repository root, resolved by walking up from the current directory.
final String repoRoot = _repoRoot();

String _repoRoot() {
  Directory dir = Directory.current;
  for (var i = 0; i < 8; i++) {
    if (Directory('${dir.path}/distributions').existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return Directory.current.path;
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('build_test_');
    for (final name in <String>['minimal', 'official', 'runtime-weather']) {
      _copyDir(
        Directory('$repoRoot/distributions/$name'),
        Directory('${root.path}/distributions/$name'),
      );
    }
  });

  tearDown(() async {
    if (root.existsSync()) {
      await root.delete(recursive: true);
    }
  });

  test('generate step writes pubspec and main for minimal', () async {
    final out = StringBuffer();
    final code = await runBuild(
      <String>['distributions/minimal'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: out,
      err: StringBuffer(),
      compile: false,
    );
    expect(code, ExitCode.success);

    final pubspec = File(
      '${root.path}/build/distributions/minimal/pubspec.yaml',
    );
    expect(pubspec.existsSync(), isTrue);
    expect(
      pubspec.readAsStringSync(),
      contains('name: alteri_one_build_minimal'),
    );

    final main = File('${root.path}/build/distributions/minimal/bin/main.dart');
    expect(main.existsSync(), isTrue);
    final source = main.readAsStringSync();
    expect(source, contains('runAlteriOne'));
    expect(source, contains('LlamaCppProvider'));
    // Option B: the generated main registers built-ins through a
    // `registerBuiltIns` closure and never constructs the context itself.
    expect(source, contains('registerBuiltIns'));
    expect(source, isNot(contains('BuiltInExtensionContext')));
    // Minimal has no extensions, so no extension package is imported.
    expect(source, isNot(contains('alteri_one_ext_')));
    // No runtime module is generated either.
    expect(
      Directory('${root.path}/build/distributions/minimal/modules')
          .existsSync(),
      isFalse,
    );
  });

  test(
    'official build names the built-in extensions incl. mcp and lsp',
    () async {
      final out = StringBuffer();
      final code = await runBuild(
        <String>['distributions/official'],
        root: root.path,
        workspaceRoot: repoRoot,
        out: out,
        err: StringBuffer(),
        compile: false,
      );
      expect(code, ExitCode.success);

      final main = File(
        '${root.path}/build/distributions/official/bin/main.dart',
      ).readAsStringSync();
      expect(main, contains('alteri_one_ext_weather'));
      expect(main, contains('alteri_one_ext_memory_hive'));
      expect(main, contains('alteri_one_ext_workspace'));
      expect(main, contains('alteri_one_ext_mcp'));
      expect(main, contains('alteri_one_ext_lsp'));
      // Option B: built-ins are registered through the closure, not a context
      // the generated file constructs.
      expect(main, contains('registerBuiltIns'));
      expect(main, isNot(contains('BuiltInExtensionContext')));
      // The generated registration must not be `const`: `McpExtension` and
      // `LspExtension` have non-const constructors, so a `const` here would
      // make the official main.dart fail to compile (M7 Step 8).
      expect(main, contains('McpExtension().register(ctx)'));
      expect(main, contains('LspExtension().register(ctx)'));
      expect(main, isNot(contains('const McpExtension')));
      expect(main, isNot(contains('const LspExtension')));
    },
  );

  test('an unknown key is rejected', () async {
    final dir = await Directory('${root.path}/distributions/bad').create();
    await File('${dir.path}/distribution.yaml').writeAsString(
      'name: bad\n'
      'version: 0.0.1\n'
      'mode: local\n'
      'providers: []\n'
      'extensions: []\n'
      'bogus_key: true\n',
    );
    final err = StringBuffer();
    final code = await runBuild(
      <String>['distributions/bad'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: err,
      compile: false,
    );
    expect(code, ExitCode.configuration);
    expect(err.toString(), contains('invalid distribution.yaml'));
  });

  test('a bad load mode is rejected', () async {
    final dir = await Directory('${root.path}/distributions/bad').create();
    await File('${dir.path}/distribution.yaml').writeAsString(
      'name: bad\n'
      'version: 0.0.1\n'
      'mode: local\n'
      'providers: []\n'
      'extensions:\n'
      '  - package: alteri_one_ext_weather\n'
      '    version: ^0.0.1\n'
      '    load: sometimes\n',
    );
    final err = StringBuffer();
    final code = await runBuild(
      <String>['distributions/bad'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: err,
      compile: false,
    );
    expect(code, ExitCode.configuration);
    expect(err.toString(), contains('unknown load mode'));
  });

  test('the module signing invocation binds the key id', () {
    final args = moduleSigningArguments(
      signerScript: '/repo/tools/signing/bin/signing.dart',
      modulePath: '/tmp/weather.aot',
      specPath: '/tmp/weather.aot.spec.json',
      keyId: 'owner-2026',
      keyPath: '/tmp/signing.key',
      trustPath: '/tmp/trust.yaml',
      sidecarPath: '/tmp/weather.aot.json',
    );

    expect(args, contains('build-module'));
    expect(
      args,
      containsAllInOrder(<String>[
        'run',
        '/repo/tools/signing/bin/signing.dart',
        'build-module',
        '--module',
        '/tmp/weather.aot',
      ]),
    );
    expect(
      args,
      containsAllInOrder(<String>[
        '--spec',
        '/tmp/weather.aot.spec.json',
        '--key-id',
        'owner-2026',
        '--key',
        '/tmp/signing.key',
        '--trust',
        '/tmp/trust.yaml',
        '--out',
        '/tmp/weather.aot.json',
      ]),
    );
  });

  test('--install is a boolean flag and takes no value', () async {
    final accepted = await runBuild(
      <String>['distributions/minimal', '--install'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: StringBuffer(),
      compile: false,
    );
    expect(accepted, ExitCode.success);

    final err = StringBuffer();
    final rejected = await runBuild(
      <String>['distributions/minimal', '--install=now'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: err,
      compile: false,
    );
    expect(rejected, ExitCode.usage);
    expect(err.toString(), contains('--install does not take a value'));
  });

  test('--install without a completed build copies nothing', () async {
    final home = await Directory.systemTemp.createTemp('alterione_home_');
    addTearDown(() async {
      if (home.existsSync()) await home.delete(recursive: true);
    });
    final code = await runBuild(
      <String>['distributions/minimal', '--install'],
      root: root.path,
      workspaceRoot: repoRoot,
      environment: <String, String>{
        ...Platform.environment,
        'ALTERIONE_HOME': home.path,
      },
      out: StringBuffer(),
      err: StringBuffer(),
      compile: false,
    );

    expect(code, ExitCode.success);
    expect(
      Directory('${home.path}/.local/share/alterione/extensions').existsSync(),
      isFalse,
    );
  });

  test('--install never installs a stale staged pair', () async {
    final home = await Directory.systemTemp.createTemp('alterione_home_');
    addTearDown(() async {
      if (home.existsSync()) await home.delete(recursive: true);
    });
    final configDir = Directory('${home.path}/.config/alterione')
      ..createSync(recursive: true);
    const keyId = 'stale-key';
    final signer = ExtensionSigner();
    final pair = await signer.generateKeyPair();
    File('${configDir.path}/trust.yaml').writeAsStringSync(
      'keys:\n  - key_id: $keyId\n    public_key: ${pair.publicKey}\n',
    );
    File('${configDir.path}/signing.key').writeAsStringSync(pair.privateKey);

    // A pair a previous build staged and signed with a still-trusted key.
    final staging = Directory(
      '${root.path}/build/distributions/minimal/extensions',
    )..createSync(recursive: true);
    final module = File('${staging.path}/stale.aot')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final manifest = <String, Object?>{
      'id': 'stale',
      'version': '1.0.0',
      'contract': '0.8.0',
      'sdk': '3.14.0',
      'target': 'linux-x64',
      'provides': <String, Object?>{
        'tools': <String>[],
        'triggers': <String>[],
        'channels': <String>[],
        'context': <String>[],
        'memory_backend': false,
        'skills': <String>[],
      },
      'permissions': <String>[],
      'observes': <String>[],
      'sha256': sha256Hex(module.readAsBytesSync()),
      'key_id': keyId,
    };
    manifest['signature'] = await signer.sign(
      manifest,
      privateKey: pair.privateKey,
    );
    File('${module.path}.json').writeAsStringSync(jsonEncode(manifest));

    final out = StringBuffer();
    final code = await runBuild(
      <String>['distributions/minimal', '--install'],
      root: root.path,
      workspaceRoot: repoRoot,
      environment: <String, String>{
        ...Platform.environment,
        'ALTERIONE_HOME': home.path,
      },
      out: out,
      err: StringBuffer(),
      compile: false,
    );

    expect(code, ExitCode.success);
    // The distribution no longer declares that module: the stale staging
    // directory was cleared and nothing was installed.
    expect(staging.existsSync(), isFalse);
    expect(
      Directory('${home.path}/.local/share/alterione/extensions').existsSync(),
      isFalse,
    );
  });

  test('a --key-id value that is a flag is a usage error', () async {
    final err = StringBuffer();
    final code = await runBuild(
      <String>['distributions/minimal', '--key-id', '--install'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: err,
      compile: false,
    );

    expect(code, ExitCode.usage);
    expect(err.toString(), contains('--key-id needs a non-empty value'));
  });

  group('installStagedPairs', () {
    late Directory staging;
    late Directory data;
    late Directory config;

    setUp(() {
      staging = Directory('${root.path}/staging')..createSync(recursive: true);
      data = Directory('${root.path}/data/extensions')
        ..createSync(recursive: true);
      config = Directory('${root.path}/config')..createSync(recursive: true);
    });

    File stagePair(String id, List<int> bytes) {
      final module = File('${staging.path}/$id.aot')..writeAsBytesSync(bytes);
      File('${module.path}.json').writeAsStringSync('{"id":"$id"}');
      return module;
    }

    Future<void> install({
      required Future<void> Function(String sidecarPath)? verify,
      StringSink? out,
    }) => installStagedPairs(
      stagingDir: staging.path,
      dataExtensionsDir: data.path,
      configDir: config.path,
      trustPath: '${config.path}/trust.yaml',
      verify: verify,
      out: out ?? StringBuffer(),
    );

    List<String> dotFiles() => data
        .listSync()
        .map((entity) => entity.path.split(Platform.pathSeparator).last)
        .where((name) => name.startsWith('.'))
        .toList();

    test(
      'copies a verified pair and never creates the approval file',
      () async {
        stagePair('weather', <int>[1, 2, 3]);
        final out = StringBuffer();
        final verified = <String>[];

        await install(
          verify: (sidecar) async => verified.add(sidecar),
          out: out,
        );

        expect(File('${data.path}/weather.aot').readAsBytesSync(), <int>[
          1,
          2,
          3,
        ]);
        expect(File('${data.path}/weather.aot.json').existsSync(), isTrue);
        expect(verified, <String>['${staging.path}/weather.aot.json']);
        expect(
          File('${config.path}/extensions/weather.yaml').existsSync(),
          isFalse,
        );
        expect(
          out.toString(),
          contains(
            'create ${config.path}/extensions/weather.yaml to approve this '
            'extension',
          ),
        );
        expect(dotFiles(), isEmpty);
      },
    );

    test('a failing verify copies nothing', () async {
      stagePair('alpha', <int>[1]);
      stagePair('beta', <int>[2]);

      await expectLater(
        install(
          verify: (sidecar) async {
            if (sidecar.contains('beta')) {
              throw const BuildException('signature rejected');
            }
          },
        ),
        throwsA(
          isA<BuildException>().having(
            (error) => error.message,
            'message',
            allOf(contains('beta'), contains('failed verification')),
          ),
        ),
      );

      expect(data.listSync(), isEmpty);
    });

    test('installing twice replaces the pair cleanly', () async {
      final staged = stagePair('weather', <int>[1, 2, 3]);
      await install(verify: (sidecar) async {});

      staged.writeAsBytesSync(<int>[4, 5, 6]);
      File('${staged.path}.json').writeAsStringSync('{"id":"weather","v":2}');
      await install(verify: (sidecar) async {});

      expect(File('${data.path}/weather.aot').readAsBytesSync(), <int>[
        4,
        5,
        6,
      ]);
      expect(
        File('${data.path}/weather.aot.json').readAsStringSync(),
        contains('"v":2'),
      );
      expect(dotFiles(), isEmpty);
    });

    test('an absent staging directory installs nothing', () async {
      staging.deleteSync(recursive: true);

      await install(verify: (sidecar) async => fail('verify must not run'));

      expect(data.listSync(), isEmpty);
    });
  });

  test('a --key-id without a value is a usage error', () async {
    final err = StringBuffer();
    final code = await runBuild(
      <String>['distributions/minimal', '--key-id'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: err,
      compile: false,
    );

    expect(code, ExitCode.usage);
    expect(err.toString(), contains('--key-id needs a non-empty value'));
  });

  test('a bare --key-id reports the flag, not the missing directory', () async {
    final err = StringBuffer();
    final code = await runBuild(
      <String>['--key-id'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: err,
      compile: false,
    );

    expect(code, ExitCode.usage);
    expect(err.toString(), contains('--key-id needs a non-empty value'));
    expect(
      err.toString(),
      isNot(contains('a distribution directory is required')),
    );
  });

  test('a runtime distribution needs --key-id before generation', () async {
    final err = StringBuffer();
    final code = await runBuild(
      <String>['distributions/runtime-weather'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: StringBuffer(),
      err: err,
      compile: false,
    );

    expect(code, ExitCode.usage);
    expect(
      err.toString(),
      contains(
        '--key-id is required when the distribution has a load: runtime '
        'extension',
      ),
    );
    expect(
      Directory('${root.path}/build/distributions/runtime-weather')
          .existsSync(),
      isFalse,
    );
  });

  test('full build compiles a runnable minimal binary (T11)', () async {
    final compile = Platform.environment['ALTERIONE_BUILD_COMPILE'] == '1';
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runBuild(
      <String>['distributions/minimal'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: out,
      err: err,
      compile: compile,
    );
    expect(code, ExitCode.success, reason: err.toString());
    if (compile) {
      expect(out.toString(), contains('compiling for linux'));
      expect(
        out.toString(),
        contains('build: bundle at build/bundle/bin/main'),
      );
    }
  }, skip: compileEnabled() ? false : null);

  test(
    'a full build with no runtime modules installs nothing and clears staging',
    () async {
      final home = await Directory.systemTemp.createTemp('alterione_home_');
      addTearDown(() async {
        if (home.existsSync()) await home.delete(recursive: true);
      });
      final configDir = Directory('${home.path}/.config/alterione')
        ..createSync(recursive: true);
      const keyId = 'stale-key';
      final signer = ExtensionSigner();
      final pair = await signer.generateKeyPair();
      File('${configDir.path}/trust.yaml').writeAsStringSync(
        'keys:\n  - key_id: $keyId\n    public_key: ${pair.publicKey}\n',
      );
      final staging = Directory(
        '${root.path}/build/distributions/minimal/extensions',
      )..createSync(recursive: true);
      final module = File('${staging.path}/stale.aot')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final manifest = <String, Object?>{
        'id': 'stale',
        'version': '1.0.0',
        'contract': '0.8.0',
        'sdk': '3.14.0',
        'target': 'linux-x64',
        'provides': <String, Object?>{
          'tools': <String>[],
          'triggers': <String>[],
          'channels': <String>[],
          'context': <String>[],
          'memory_backend': false,
          'skills': <String>[],
        },
        'permissions': <String>[],
        'observes': <String>[],
        'sha256': sha256Hex(module.readAsBytesSync()),
        'key_id': keyId,
      };
      manifest['signature'] = await signer.sign(
        manifest,
        privateKey: pair.privateKey,
      );
      File('${module.path}.json').writeAsStringSync(jsonEncode(manifest));

      final out = StringBuffer();
      final code = await runBuild(
        <String>['distributions/minimal', '--install'],
        root: root.path,
        workspaceRoot: repoRoot,
        environment: <String, String>{
          ...Platform.environment,
          'ALTERIONE_HOME': home.path,
        },
        out: out,
        err: StringBuffer(),
      );

      expect(code, ExitCode.success);
      // The minimal build has no runtime entry: the stale pair is gone and the
      // install step is skipped instead of installing it.
      expect(staging.existsSync(), isFalse);
      expect(out.toString(), contains('no runtime modules to install'));
      expect(
        Directory('${home.path}/.local/share/alterione/extensions')
            .existsSync(),
        isFalse,
      );
    },
    skip: compileEnabled()
        ? false
        : 'set ALTERIONE_BUILD_COMPILE=1 to run a full build',
    timeout: const Timeout(Duration(minutes: 3)),
  );

  // The official build carries built-in extensions with non-const constructors
  // (`McpExtension`, `LspExtension`); compiling it catches a regression to a
  // `const` registration in the generated main.dart (M7 Step 8).
  test('full build compiles a runnable official binary (T11)', () async {
    final compile = Platform.environment['ALTERIONE_BUILD_COMPILE'] == '1';
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runBuild(
      <String>['distributions/official'],
      root: root.path,
      workspaceRoot: repoRoot,
      out: out,
      err: err,
      compile: compile,
    );
    expect(code, ExitCode.success, reason: err.toString());
    if (compile) {
      expect(out.toString(), contains('compiling for linux'));
    }
  }, skip: compileEnabled() ? false : null);

  test(
    'full build stages a verified weather module',
    () async {
      final keyId = 'build-test';
      final home = await Directory.systemTemp.createTemp('alterione_home_');
      addTearDown(() async {
        if (home.existsSync()) await home.delete(recursive: true);
      });
      final pair = await ExtensionSigner().generateKeyPair();
      final configDir = Directory('${home.path}/.config/alterione');
      configDir.createSync(recursive: true);
      File('${configDir.path}/signing.key').writeAsStringSync(pair.privateKey);
      File('${configDir.path}/trust.yaml').writeAsStringSync(
        'keys:\n  - key_id: $keyId\n    public_key: ${pair.publicKey}\n',
      );
      final environment = <String, String>{
        ...Platform.environment,
        'ALTERIONE_HOME': home.path,
      };

      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runBuild(
        <String>[
          'distributions/runtime-weather',
          '--key-id',
          keyId,
          '--install',
        ],
        root: root.path,
        workspaceRoot: repoRoot,
        environment: environment,
        out: out,
        err: err,
      );
      expect(code, ExitCode.success, reason: err.toString());
      expect(
        out.toString(),
        contains('build: bundle at build/bundle/bin/main'),
      );

      final buildDir = '${root.path}/build/distributions/runtime-weather';
      expect(File('$buildDir/build/bundle/bin/main').existsSync(), isTrue);
      final sharedLibraries = Directory('$buildDir/build/bundle/lib')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.so'));
      expect(sharedLibraries, isNotEmpty);

      final aot = File('$buildDir/extensions/weather.aot');
      expect(aot.existsSync(), isTrue);
      final sidecar = File('$buildDir/extensions/weather.aot.json');
      expect(sidecar.existsSync(), isTrue);
      expect(
        File('$buildDir/extensions/weather.aot.spec.json').existsSync(),
        isFalse,
      );

      final manifest =
          jsonDecode(sidecar.readAsStringSync()) as Map<String, Object?>;
      expect(manifest['id'], 'weather');
      expect(manifest['key_id'], keyId);
      expect(manifest['sha256'], sha256Hex(aot.readAsBytesSync()));

      // --install copies the verified pair to the temporary home and prints the
      // approval hint; it never creates the approval file itself.
      final installed = '${home.path}/.local/share/alterione/extensions';
      expect(File('$installed/weather.aot').existsSync(), isTrue);
      expect(File('$installed/weather.aot.json').existsSync(), isTrue);
      expect(
        File('${configDir.path}/extensions/weather.yaml').existsSync(),
        isFalse,
      );
      expect(
        out.toString(),
        contains(
          'create ${configDir.path}/extensions/weather.yaml to approve this '
          'extension',
        ),
      );

      // A second temporary root, so the earlier successful build cannot hide a
      // staged file: omitting --key-id must exit 2 before generation.
      final second = await Directory.systemTemp.createTemp('build_test_');
      addTearDown(() async {
        if (second.existsSync()) await second.delete(recursive: true);
      });
      _copyDir(
        Directory('$repoRoot/distributions/runtime-weather'),
        Directory('${second.path}/distributions/runtime-weather'),
      );
      final missingErr = StringBuffer();
      final missing = await runBuild(
        <String>['distributions/runtime-weather'],
        root: second.path,
        workspaceRoot: repoRoot,
        environment: environment,
        out: StringBuffer(),
        err: missingErr,
      );
      expect(missing, ExitCode.usage);
      expect(missingErr.toString(), contains('--key-id is required'));
      final extensions = Directory(
        '${second.path}/build/distributions/runtime-weather/extensions',
      );
      expect(extensions.existsSync(), isFalse);

      // An untrusted key id is a signing failure (exit 5): the build maps it to
      // a configuration error and must not leave a half-staged pair behind.
      final third = await Directory.systemTemp.createTemp('build_test_');
      addTearDown(() async {
        if (third.existsSync()) await third.delete(recursive: true);
      });
      _copyDir(
        Directory('$repoRoot/distributions/runtime-weather'),
        Directory('${third.path}/distributions/runtime-weather'),
      );
      final unknownErr = StringBuffer();
      final unknown = await runBuild(
        <String>['distributions/runtime-weather', '--key-id', 'not-trusted'],
        root: third.path,
        workspaceRoot: repoRoot,
        environment: environment,
        out: StringBuffer(),
        err: unknownErr,
      );
      expect(unknown, ExitCode.configuration);
      expect(unknownErr.toString(), contains('unknownKey'));
      final unknownExtensions =
          '${third.path}/build/distributions/runtime-weather/extensions';
      expect(File('$unknownExtensions/weather.aot').existsSync(), isFalse);
      expect(File('$unknownExtensions/weather.aot.json').existsSync(), isFalse);
    },
    skip: compileEnabled()
        ? false
        : 'set ALTERIONE_BUILD_COMPILE=1 to run the AOT module build',
    // Three full builds (bundle + module) exceed the 30 s default.
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

/// Whether the full compile is enabled for this run.
bool compileEnabled() => Platform.environment['ALTERIONE_BUILD_COMPILE'] == '1';

void _copyDir(Directory source, Directory target) {
  target.createSync(recursive: true);
  for (final entity in source.listSync()) {
    final name = entity.path.split(Platform.pathSeparator).last;
    final dest = '${target.path}${Platform.pathSeparator}$name';
    if (entity is Directory) {
      _copyDir(entity, Directory(dest));
    } else if (entity is File) {
      entity.copySync(dest);
    }
  }
}

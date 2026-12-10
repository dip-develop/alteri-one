// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:build/build.dart';

import 'tokens_codegen.dart';

/// Creates the builder that compiles `tokens.yaml` into `tokens.g.dart`.
Builder tokensBuilder(BuilderOptions options) => const _TokensBuilder();

final class _TokensBuilder implements Builder {
  const new();

  @override
  Map<String, List<String>> get buildExtensions => const <String, List<String>>{
    '^tokens.yaml': <String>['lib/src/tokens.g.dart'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    final String source = await buildStep.readAsString(buildStep.inputId);
    final TokenSpec spec = TokenSpec.parse(
      source,
      origin: buildStep.inputId.path,
    );
    await buildStep.writeAsString(
      AssetId(buildStep.inputId.package, 'lib/src/tokens.g.dart'),
      renderTokensSource(spec),
    );
  }
}

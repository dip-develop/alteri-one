// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// The pure-Dart half of the AlteriOne design tokens.
///
/// This entry point has no Flutter dependency: `TokenSpec.parse` loads and
/// validates `tokens.yaml`, and `renderTokensSource` renders the Flutter
/// `ThemeExtension` source. Use it from pure-Dart packages such as
/// `clients/site` and from the M11 CSS generator.
///
/// Flutter clients use `package:alteri_one_design/alteri_one_design.dart`
/// instead, which exports the generated `AlteriOneTokens`.
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

export 'src/tokens_codegen.dart';

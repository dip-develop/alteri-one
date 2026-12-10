// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Design tokens for AlteriOne.
///
/// `tokens.yaml` is the single source: the `alteri_one_design` builder compiles
/// it into [AlteriOneTokens], a Flutter `ThemeExtension`, and M11 adds the CSS
/// variables for the website. Clients take design tokens from here and must not
/// hard-code colours.
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

export 'src/tokens.g.dart';

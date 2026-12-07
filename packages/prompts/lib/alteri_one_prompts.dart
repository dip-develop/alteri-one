// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Prompt rendering for AlteriOne: `.prompt` files (dotprompt) with JSON Schema
/// in the frontmatter, rendering, and input validation. See
/// `docs/spec/prompts-config.md` section 13.
///
/// The package validates input before rendering because dotprompt 2.0.1 has no
/// strict mode (spike T8). Untrusted fragments arrive already wrapped by the
/// caller; the renderer never builds or re-implements the delimiter, and the
/// template linter restricts raw triple braces to `untrusted_` variables.
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

export 'src/errors.dart';
export 'src/input_validator.dart';
export 'src/prompt_file.dart';
export 'src/prompt_renderer.dart';
export 'src/template_linter.dart';

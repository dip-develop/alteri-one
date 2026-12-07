// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Signs loaded AOT extensions with the project key or an author's key. Signing keys
/// are stored outside the repository and never appear in code or tests. The trust
/// policy is described in `docs/security/`.
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

export 'package:alteri_one_extension_signing/alteri_one_extension_signing.dart';

export 'src/key_store.dart';
export 'src/trust_reader.dart';

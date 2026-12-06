// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Signing, hashing, trust-anchor parsing, and manifest verification for
/// loaded AlteriOne extensions.
///
/// Part of the [AlteriOne](https://alteri.one) monorepo.
library;

export 'src/extension_signer.dart';
export 'src/extension_verifier.dart';
export 'src/hex.dart';
export 'src/sha256_hex.dart';
export 'src/trust_anchor.dart';
export 'src/verification_failure.dart';

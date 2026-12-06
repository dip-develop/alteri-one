// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

import 'package:cryptography/cryptography.dart';

import 'hex.dart';

/// Returns the SHA-256 digest of [bytes] as lowercase hex.
///
/// Synchronous and pure Dart, so the module-integrity check can run without
/// yielding. `cryptography` supplies both this digest and the Ed25519
/// signature, keeping one cryptographic dependency.
String sha256Hex(List<int> bytes) =>
    encodeHex(Sha256().toSync().hashSync(bytes).bytes);

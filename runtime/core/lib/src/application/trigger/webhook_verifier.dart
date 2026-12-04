// Copyright 2026 The AlteriOne Authors.
// SPDX-License-Identifier: Apache-2.0

/// Verifies a webhook HMAC-SHA256 signature over the raw request body
/// (docs/spec/security.md, section 17.1; docs/spikes/m9-triggers-services.md,
/// decision 2).
///
/// The signature header is `X-AlteriOne-Signature: sha256=<lowercase-hex>`,
/// where the hex is `HMAC-SHA256(secret, rawBodyBytes)`. The comparison is
/// constant-time so a caller cannot learn the expected signature by timing.
/// The secret is the trigger's resolved `webhookSecret` and is never logged.
library;

import 'package:crypto/crypto.dart';

/// The signature header prefix (`sha256=`).
const String webhookSignaturePrefix = 'sha256=';

/// Whether [header] is a valid `X-AlteriOne-Signature` for [rawBody] under
/// [secret].
///
/// Returns `false` for a missing or malformed header (a wrong prefix, a
/// non-hex or wrong-length digest) and for a mismatch. The comparison is
/// constant-time over the hex strings.
bool verify({
  required List<int> secret,
  required List<int> rawBody,
  required String? header,
}) {
  if (header == null || !header.startsWith(webhookSignaturePrefix)) {
    return false;
  }
  final provided = header.substring(webhookSignaturePrefix.length);
  final expected = Hmac(sha256, secret).convert(rawBody).toString();
  return _constantTimeEquals(expected, provided);
}

/// Constant-time equality of two ASCII strings; length differences short-circuit
/// (the length is not secret).
bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

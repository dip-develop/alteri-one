# 0044. Extension trust anchor and verifier package

- Status: Accepted
- Date: 2026-12-05

## Context

Before this change every signature check lived in `tools/signing`: the
`ExtensionSigner` and the CLI were the only code that hashed a module or
verified an Ed25519 signature. `runtime/core` had the `ManifestVerifier` port
but only a fail-closed implementation that rejects every module, because the
dependency rules forbid a `core -> tools` edge and there was no package that
could supply the check.

The policy documents used a "trust set" without defining it:
`docs/security/signing.md` and `docs/security/key-rotation.md` told the operator
to add or remove a public key, but no file, shape, or lookup rule existed. A
manifest also had no key id before issue #220, so a verifier could not select a
key without trying every trusted key.

Issue #220 adds `key_id` to `ExtensionManifest` (batch 1) and needs the runtime
to verify a loaded extension itself. The signer and verifier must share one
canonical implementation; duplicating it is how the signed and verified bytes
drift apart.

## Decision

Add the pure-Dart package `packages/extension_signing`
(`alteri_one_extension_signing` 0.1.0). It owns the Ed25519 signer, the hex
helpers, `sha256Hex`, `TrustAnchor`/`TrustedKey`, `ExtensionVerifier`, and
`VerificationFailure`. It depends only on `alteri_one_contracts` and
`cryptography`; `tools/signing` keeps `KeyStore` and the CLI and re-exports the
package.

The trust set is `<config>/trust.yaml`
(`~/.config/alterione/trust.yaml`, or under `ALTERIONE_HOME`):

```yaml
keys:
  - key_id: owner-2026
    public_key: <ed25519 public key, hex>
    status: active                     # optional; `revoked` expires the key
    not_after: 2027-01-01T00:00:00Z   # optional
    revoked_at: 2026-06-01T00:00:00Z  # optional; informational
```

- An absent file is a configuration error and the caller fails closed; it is
  never treated as "trust everything".
- An empty `keys` list trusts nothing.
- `status` is `active` (the default) or `revoked`; a revoked key is resolved to
  a past `not_after`, so a manifest that still names it fails `revokedKey`.
- `not_after` is enforced as a revoked key: a key past it rejects with
  `revokedKey`. Removing the key is the other revocation path.
- `revoked_at` records when the key was revoked; it is informational only.

The verifier runs a fixed order and reports the first broken link:
`key_id` present (`missingKeyId`), anchor lookup (`unknownKey`), `not_after`
(`revokedKey`), module SHA-256 (`hashMismatch`), Ed25519 over
`canonicalJson(manifestJson)` (`badSignature`), then `ExtensionManifest` parsing
(`malformedManifest`). `key_id` and `sha256` are part of the signed payload
because canonical JSON excludes only `signature`.

The new `runtime/core -> packages/extension_signing` edge is approved as
requirement R1 in issue #220. `runtime/core` may import the package; it still
may not import `tools/signing`, and `packages/extension_signing` depends on
nothing from `runtime/*`.

## Alternatives

- **Put `cryptography` in `packages/contracts`.** Rejected: `contracts` is the
  protocol and DTO package, and adding a cryptographic implementation would
  give every runtime and client consumer a transitive crypto dependency for a
  feature only the signing path uses.
- **Duplicate the verifier inside `runtime/core`.** Rejected: two canonical-JSON
  and signature implementations would drift, and a fix to the hash or key
  handling would have to land twice. The signer and verifier must share one
  implementation.
- **Supply the implementation from `runtime/bin`.** Rejected: `runtime/bin`
  depends on `core`, not the reverse, and the dependency rules forbid the
  `core -> bin` edge and a `core -> tools` edge. Wiring it through DI would
  still leave `core` unable to name the type.
- **A "trust everything" default when `trust.yaml` is missing.** Rejected: it
  turns a missing configuration file into an unsigned-extension path.

## Consequences

- `runtime/core` can inject a signing-backed `ManifestVerifier` without a
  dependency-rule violation; the adapter that reads the sidecar and calls
  `ExtensionVerifier` ships as `SignedManifestVerifier` in `runtime/core`, and
  the isolate transport verifies before spawning and again after `hello`.
- `tools/signing` loses its direct `cryptography` dependency and becomes a thin
  CLI plus `KeyStore` over the package.
- A new public package joins the semver and changelog rules of `packages/`.
- Existing installations need a `trust.yaml` now that verification is wired;
  without one the verifier trusts nothing and loaded extensions are rejected.
- The package is guarded by tests that assert it imports neither `dart:io` nor
  `yaml`, and `tools/arch_check` encodes the new allowed edge.
- Rotation becomes "add the new key to `trust.yaml`, then re-sign"; revocation
  becomes "remove the key or set `not_after`". Both are documented in
  `docs/security/signing.md`.

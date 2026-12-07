# Extension signing-key policy

> Status: current

This document is the public signing-key policy referenced by
`docs/spec/security.md` (section 17.3) and `docs/spec/extensions.md`
(section 11.4); the verifier package and the trust-anchor decision are
[ADR-0044](../adr/0044-extension-trust-anchor-and-verifier-package.md). It
describes how loaded extensions are signed, where the keys live, how the trust
set is defined, and how keys are issued, rotated, and revoked.

## What is signed

An extension is an AOT module plus a sidecar manifest `<module>.json` (for
example `weather.aot` and `weather.aot.json`). The signature is Ed25519 (RFC
8032) over the **canonical JSON** of the manifest: object keys are sorted
recursively, insignificant whitespace is removed, and the `signature` field
itself is excluded. `key_id` and `sha256` are therefore part
of the signed payload and cannot be changed without invalidating the signature.

The signer (`tools/signing`) and the verifier (`packages/extension_signing`)
both compute the canonical form with the shared `canonicalJson` function in
`packages/contracts`, so they hash identical bytes (`docs/spec/contracts.md`,
section 10.5). The signature is stored in the manifest `signature` field as a
hex string.

The owner verifies the signature and the sha256 of the module before a loaded
extension is approved; an unsigned or tampered extension is rejected.

## Algorithms and library

- Signature: Ed25519 (`cryptography` package, pure-Dart `Ed25519`).
- Hashing (module integrity): SHA-256 (`Sha256`), exposed as `sha256Hex`.
- The implementation lives in `packages/extension_signing`; `tools/signing`
  keeps the key store and CLI and re-exports it. The `cryptography` dependency
  is recorded in `docs/spec/architecture.md` (sections 4 and 6).

## The trust set

The trust set is the file `<config>/trust.yaml` — by default
`~/.config/alterione/trust.yaml`, or under `ALTERIONE_HOME` when set:

```yaml
keys:
  - key_id: owner-2026
    public_key: <ed25519 public key, hex>
    status: active                     # optional; `revoked` expires the key
    not_after: 2027-01-01T00:00:00Z   # optional, ISO-8601
    revoked_at: 2026-06-01T00:00:00Z  # optional; informational
```

- A manifest's `key_id` selects exactly one entry. A missing `key_id` fails
  with `missingKeyId`; an id that is not listed fails with `unknownKey`.
- `status` is `active` (the default) or `revoked`. A revoked key is treated as
  past its `not_after`, so a manifest that still names it fails `revokedKey`.
- `not_after` is the last instant the key is trusted. A key used after it fails
  with `revokedKey`; omit the field for a key without an expiry.
- `revoked_at` records when the key was revoked; it is informational only and
  does not change verification.
- A missing `trust.yaml` is a configuration error and the verifier fails
  closed. It is never treated as "trust everything". An anchor with an empty
  `keys` list trusts nothing.
- The trust set holds public keys only. It never enters the model context, an
  extension, or the repository with a private key.

## Where keys live

- The private key is a hex string in a file **outside the repository**, by
  default `<config>/signing.key` (`~/.config/alterione/signing.key`, or under
  `ALTERIONE_HOME` when set).
- On POSIX the file is created and then restricted to mode `0600` (owner
  read/write); a too-loose mode is repaired on load.
- On Windows there are no POSIX mode bits, so the `0600` repair is skipped and
  the file relies on the per-user profile ACL. This is a documented limitation.
- The OS keyring (macOS Keychain, Linux Secret Service, Windows Credential
  Manager) is **post-MVP** (T19 resolved; [ADR-0052](../adr/0052-os-keyring-post-mvp.md));
  the `0600` file is the current store.
- Secrets and key material never enter the model context. Signing keys are used
  only by `tools/signing` (to sign) and `packages/extension_signing` (to verify),
  never by an extension or the LLM.

## Issuing a key

```sh
dart run tools/signing/bin/signing.dart keygen
```

`keygen` generates a fresh Ed25519 key pair, writes the private key to the
`0600` key file, and prints the public key to stdout. Add that public key to
`trust.yaml` under a new `key_id`; the private key stays in the key file.

## Signing an extension

`alterione build` is the normal path for a `load: runtime` extension: it compiles
the module, assembles the unsigned manifest from `<package>/extension.yaml` and
the recording harness, and calls `tools/signing build-module` to write
`build/distributions/<name>/extensions/<id>.aot.json` next to `<id>.aot`
(ADR-0046). `build-module` hashes the module, sets `sha256` and `key_id`, signs
the manifest, verifies the signature against the trust anchor, and writes the
sidecar only when every check passes. `--key-id` is required and must name a key
in `trust.yaml`; an unknown or revoked key, or a private key that does not match
it, exits 5 and writes nothing.

The lower-level commands remain for manual use and for rotating or re-signing an
existing manifest.

```sh
dart run tools/signing/bin/signing.dart sign \
  --manifest <module>.json \
  --key-id owner-2026
```

`sign` requires `--key-id`. It writes the id into the manifest `key_id` field
**before** computing the signature, signs the canonical JSON with the private
key in the key file, writes the hex signature back to the manifest, and prints
it to stdout. The `key_id` must name a key in the verifier's trust set, or
verification fails with `unknownKey`.

## Verifying a signature

```sh
dart run tools/signing/bin/signing.dart verify \
  --manifest build/distributions/<name>/extensions/weather.aot.json \
  --trust ~/.config/alterione/trust.yaml
```

With `--trust`, `verify` reads the anchor, takes the module bytes from the
sidecar path (the manifest path minus `.json`), and checks the key id, the
key's `not_after`, the module sha256, and the signature. It exits `0` when the
manifest is valid and non-zero otherwise.

Without `--trust`, the older raw check remains for manual use:

```sh
dart run tools/signing/bin/signing.dart verify \
  --manifest <module>.json \
  --signature <hex> --public-key <hex>
```

The core verifier performs the same checks over the same canonical JSON before
loading an extension.

## Rotation

1. Generate a new key pair (`keygen`) and add the new public key to `trust.yaml`
   under a fresh `key_id`. Keep the old entry while any loaded extension still
   uses it.
2. Re-sign the active manifests with the new private key and its `key_id`.
3. Remove the old entry once no loaded extension depends on it.

Rotation is offline: it never requires re-issuing the extensions themselves,
only re-signing their manifests.

## Revocation

- To revoke a key, remove its entry from `trust.yaml`, set its `status` to
  `revoked`, or set its `not_after` to a past instant; signatures made with the
  corresponding private key then fail verification (`unknownKey` or
  `revokedKey`).
- Timing: the daemon reads `trust.yaml` once at startup and holds the anchor in
  memory, so removing an entry or changing its `status` takes effect on the next
  verification **after a daemon restart**. A `not_after` already in the anchor
  still expires with time at the next verification, with no restart.
- To revoke a single extension, remove or disapprove it in
  `extensions/<id>.yaml`; the owner-approval loader excludes it regardless of
  signature validity.
- A compromised private key is revoked by removing its entry and rotating
  (above); the compromised key file is deleted.

## Reporting

Vulnerability reports, including signing-key issues, go through the private
channel in `SECURITY.md`, never public issues (`docs/spec/security.md`,
section 17.3).

# Signing-key rotation and revocation

> Status: current. The policy is in [`signing.md`](signing.md); this document
> is the operational procedure built on the `tools/signing` commands.

A loaded extension is signed with Ed25519 over the canonical JSON of its
manifest (the sidecar `<module>.json`, for example `weather.aot.json`), and the
core verifies the signature and the module sha256 before the owner can approve
it. The private key never enters the repository, the model context, or an
extension. The store, the trust set (`<config>/trust.yaml`), and the trust rules
are those of [`signing.md`](signing.md); this page only spells out rotation,
re-signing, and revocation.

## Key storage

- The private key is a hex string in a file outside the repository, by default
  `<config>/signing.key` (`~/.config/alterione/signing.key`, or under
  `ALTERIONE_HOME` when set).
- On POSIX the file is created and repaired to mode `0600` (owner read/write).
  On Windows the `0600` repair is skipped and the per-user profile ACL applies.
- The OS keyring (macOS Keychain, Linux Secret Service, Windows Credential
  Manager) is deferred (T19); the `0600` file is the current store.
- One key file holds one active private key. Rotate by generating a new one;
  do not overwrite a key that still signs a loaded extension.

## Commands

```sh
# Generate a key pair; print the public key and write the private key (0600).
dart run tools/signing/bin/signing.dart keygen [--out <path>]

# Sign a manifest; write key_id and the hex signature back.
dart run tools/signing/bin/signing.dart sign \
  --manifest <module>.json --key-id <id> [--key <path>]

# Verify a manifest against the trust set; exit 0 when valid.
dart run tools/signing/bin/signing.dart verify \
  --manifest <module>.json --trust <config>/trust.yaml

# Raw check without a trust set (manual use).
dart run tools/signing/bin/signing.dart verify \
  --manifest <module>.json --signature <hex> \
  [--public-key <hex> | --key <path>]
```

`keygen` prints the public key to stdout; the public key is not secret and is
what verifiers trust. `sign` requires `--key-id`, writes it into the manifest
before signing, and writes the signature back. `sign` and `verify` both compute
the same canonical JSON with the shared `canonicalJson` function in
`packages/contracts`, so they hash identical bytes.

## Rotation procedure

1. **Generate the new key pair.** Run `keygen` (optionally with `--out` to
   stage the new key beside the old one). Record the new public key.
2. **Distribute the new public key.** Add it to `<config>/trust.yaml` under a
   fresh `key_id`. Keep the old entry in the trust set while any loaded
   extension still depends on it.
3. **Re-sign every active manifest.** For each loaded extension, run `sign`
   with the new private key and the new `--key-id`; the key id and signature are
   written into the manifest.
4. **Verify each manifest.** Run `verify --trust <config>/trust.yaml` and confirm
   the exit code is `0` before the extension is loaded.
5. **Retire the old public key.** Once no loaded extension depends on the old
   key, remove its entry from `trust.yaml` and delete the old private-key file.

Rotation is offline and needs no rebuild of the extensions: only the manifests
are re-signed. The module bytes and their sha256 do not change.

## Re-signing manifests

- The signature covers the manifest, not the AOT module; the module is covered
  by its sha256 in the manifest.
- Re-sign after any change to a signed manifest field. Changing the manifest
  without re-signing makes verification fail.
- Store only the hex signature in the manifest `signature` field. Do not commit
  a private key, and do not print it into logs or test fixtures.

## Revocation

- **Revoke a key.** Remove its entry from `<config>/trust.yaml`, set its `status`
  to `revoked`, or set its `not_after` to a past instant; every signature made
  with the corresponding private key then fails verification (`unknownKey` or
  `revokedKey`).
- **Timing.** The daemon reads the anchor once at startup and holds it in
  memory, so an edit to `trust.yaml` (removing an entry, `status: revoked`)
  takes effect on the next verification **after a daemon restart**. A
  `not_after` already in the anchor expires with time at the next verification,
  without a restart.
- **Revoke one extension.** Remove or disapprove it in `extensions/<id>.yaml`;
  the owner-approval loader excludes it regardless of signature validity.
- **Compromised private key.** Remove its entry, delete the compromised key
  file, and rotate (above). Re-sign the active extensions with the new key and
  invalidate the old one everywhere it is trusted.

## Reporting

Report signing-key issues through the private channel in
[`SECURITY.md`](../../SECURITY.md), never through public issues. See section
17.3 of the [specification](../spec/security.md).

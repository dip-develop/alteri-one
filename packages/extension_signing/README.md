# alteri_one_extension_signing

> Ed25519 signing, SHA-256 hashing, the trust anchor, and manifest verification
> for AlteriOne extensions.

A public library published to pub.dev as part of AlteriOne.

**Status: pre-alpha.** APIs are not stable yet; see
[`docs/spec/roadmap.md`](https://github.com/dip-develop/alteri-one/blob/main/docs/spec/roadmap.md).

## What it does

The package owns the security primitives shared by the signer and the verifier:

- `ExtensionSigner` signs and verifies an extension manifest with Ed25519 over
  the contracts `canonicalJson`.
- `sha256Hex` returns the lowercase SHA-256 digest of the module bytes.
- `TrustAnchor` parses `<config>/trust.yaml` (`keys[].{key_id, public_key,
  not_after}`); an empty anchor trusts nothing.
- `ExtensionVerifier` checks the key id, the trust anchor, `not_after`, the
  module hash, and the signature, then returns the parsed `ExtensionManifest`.

It is pure Dart: no `dart:io`, no `yaml`, no Flutter.

## About AlteriOne

AlteriOne is a personal universal assistant: one runtime with three run modes
(`chat`, `task`, `resident`), extensions, LLM providers, and LSP and MCP
integrations. One owner per instance; no accounts, no multi-user mode.

See the [root README](https://github.com/dip-develop/alteri-one) and the [specification index](https://github.com/dip-develop/alteri-one/blob/main/docs/spec/index.md).

## License

Apache-2.0. See [LICENSE](LICENSE) in this package and the repository root.

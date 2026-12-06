# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.1.0

- Initial release: `ExtensionSigner`, `sha256Hex`, `TrustAnchor`/`TrustedKey`,
  `ExtensionVerifier`, and `VerificationFailure`, extracted from
  `tools/signing` so `runtime/core` can verify a loaded extension without a
  core -> tools edge (issue #220, ADR-0044).

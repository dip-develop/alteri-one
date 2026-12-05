# 22. Open source, license, and releases

> Part of the [AlteriOne specification](index.md).
> Status: current; reconciled with main on 2026-12-05.

Files at the repository root:
- `LICENSE` (Apache-2.0), `NOTICE`, and an SPDX header in every source file.
- `CONTRIBUTING.md`: contributions under the DCO (`git commit -s`). No CLA is required.
- `SECURITY.md`: a private channel for vulnerability reports.
- `TRADEMARK.md`: Apache-2.0 grants no rights to the name. A short policy on using the name AlteriOne.
- `CODE_OF_CONDUCT.md`.
- `docs/adr/`: decision records. Each decision in section 25 is closed by an ADR.
- Security and threat model: `docs/spec/security.md` and [`docs/security/threat-model.md`](../security/threat-model.md). Extension signing policy: [`docs/security/signing.md`](../security/signing.md); rotation and revocation: [`docs/security/key-rotation.md`](../security/key-rotation.md).

Releases:
- Public packages (`packages/`, `providers/`, `extensions/`) are versioned by `melos version` from conventional commits. Publishing follows the dependency order. When a contract changes, the versions of the related packages are bumped together.
- CI builds the `alterione` binary and personal builds on a tag. Checksums and signatures are published. Artifacts go to GitHub Releases.
- The protocol version `/v1` and the version of `alteri_one_contracts` change independently of the daemon version. A breaking protocol change is a major version.
- Loaded extensions are signed with the project key or the author's key. The trust policy is in [`docs/security/signing.md`](../security/signing.md); rotation and revocation are in [`docs/security/key-rotation.md`](../security/key-rotation.md).

Documentation:
- The API reference is generated from the code with dartdoc.
- Examples from `extensions/` run in CI; extension authoring and personal builds are in `docs/spec/extensions.md` sections 11 and 11.7.

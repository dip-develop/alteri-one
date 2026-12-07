# 0052. OS keyring is post-MVP

- Status: Accepted
- Date: 2026-12-07

## Context

[ADR-0026](0026-ed25519-signing-key-storage-canonical-json.md) chose the `0600`
key file for the Ed25519 signing key and recorded the OS keyring (macOS
Keychain, Linux Secret Service, Windows Credential Manager) as *deferred* (open
check T19). "Deferred" never said whether the keyring ships after the MVP;
issue #218 batch B8 turns the three remaining deferrals into explicit decisions
so each is a recorded choice instead of an unlisted gap.

Two constraints decide the answer. A Dart keyring client is not in
`docs/spec/architecture.md` section 6, and adding a dependency needs owner
approval (AGENTS.md, "Ask the owner before"). The Linux Secret Service is also
absent in the development container, so a Secret Service backend could not be
exercised here. The `0600` file store works on every platform the MVP supports.

## Decision

The OS keyring is post-MVP. The `0600` key file is the signing-key store: on
POSIX the file is created and restricted to mode `0600`, and a too-loose mode is
repaired on load; on Windows there are no POSIX mode bits, so no repair is
attempted and the file relies on the per-user profile ACL, a documented
limitation. No keyring library is added, and every later "deferred" mention of
the keyring means this decision.

The revisit trigger is a keyring dependency being approved in
`docs/spec/architecture.md` section 6. At that point a new ADR chooses the
library and per-platform backend, defines how existing `signing.key` files
migrate, and states the fallback when the Secret Service or the user session is
absent. Until then the keyring is out of scope.

## Alternatives

- **Implement the keyring now.** Rejected: the dependency is not approved and
  the Linux Secret Service is absent, so the backend would be untestable here.
- **Shell out to `secret-tool`, `security`, or `cmdkey`.** Rejected: an
  external process on the secret path adds a second failure mode, has no
  portable Windows form, and cannot be unit-tested in this container.
- **Replace the file with a passphrase-encrypted key.** Rejected: it makes
  unattended daemon startup interactive, which `serve` and trigger runs cannot
  do.
- **Leave "deferred" as the only record.** Rejected: issue #218 acceptance asks
  for an explicit post-MVP decision, and "deferred" is indistinguishable from an
  unlisted gap.

## Consequences

- `docs/spec/security.md` sections 17.2 and 17.3, `docs/security/signing.md`
  ("Where keys live") and the T19 row in `docs/spec/open-questions.md` point
  here; the decision text of ADR-0026 is unchanged and only its status metadata
  records the refinement.
- No code or dependency changes. The Windows ACL limitation and the plaintext
  `approvals` box note in `docs/spec/storage.md` remain accurate until a keyring
  lands.
- A future keyring needs a migration for existing key files and a documented
  behavior when the Secret Service is missing; this ADR does not pre-empt
  either.
- Verified by `docs_check` only; this is a documentation decision.

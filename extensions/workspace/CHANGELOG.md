# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.2.0

- Implement the `workspace` extension: register `workspace__list`, `workspace__read`,
  `workspace__search`, `workspace__patch`, `workspace__write`, `workspace__create`,
  `workspace__delete`, and `workspace__shell` with the section 29.1 risks
  (`patch`/`write`/`create` = `write`, `delete`/`shell` = `destructive`, reads =
  `read`), `untrustedOutput: true` on `read`/`search`, `patch` requiring exactly
  one match (returning the match count on zero/several matches without writing),
  `create` never overwriting, and `shell` running argv without a shell. All
  file-system access goes through the host-call surface (`ctx.host`, SDK 0.4.0),
  so the same code runs built-in and loaded. Requires `alteri_one_sdk` ^0.4.0.

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

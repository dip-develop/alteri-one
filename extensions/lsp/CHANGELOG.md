# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## Unreleased

- Add the in-house JSON-RPC 2.0 client (`JsonRpcClient`): `Content-Length`
  framing (tolerating a `Content-Type` header), request/response correlation by
  id, notification send, `$/cancelRequest`, `$/progress` surfaced to a sink, and
  malformed-frame handling. Pure Dart over the host process streams; no
  `dart:io`.

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

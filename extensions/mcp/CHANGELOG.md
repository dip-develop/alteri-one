# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.2.0

- Add the MCP client transports: stdio (through the host process capability)
  and Streamable HTTP (through the host HTTP capability), built on `mcp_dart`
  `^2.4.4`. Connect configured servers at extension load, register their tools
  as `mcp__{server}_{tool}` `ToolSpec`s, and route `tools/call` through the
  host. A name collision or an unsupported protocol version is a load error.
  The production extension never touches `dart:io` or `package:http`.

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

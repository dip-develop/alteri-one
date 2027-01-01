# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.4.0

- Added an optional `outputSchema` to `LlmPort.complete`, a JSON Schema the
  reply text must conform to (`response_format` with `json_schema` on
  OpenAI-compatible servers). Existing callers that omit it are unaffected.
  A provider that cannot constrain output ignores it; implementations must
  accept the parameter even when they ignore it.

## 0.3.0

- Added an additive, optional `usage` (`TokenUsage` with `inputTokens` and
  `outputTokens`) to `Turn`, so a provider can report the tokens a turn
  consumed and the core can enforce the per-run `max_tokens` and the global
  daily spending limit (docs/spec/task-mode.md, section 29.5). Existing
  callers that omit `usage` are unaffected: `Turn.usage` is `null`.

## 0.2.0

- Added the model-call vocabulary and port that every LLM provider implements:
  `Message`, `MessageRole`, `ToolCall`, `ToolResultBlock`, `Turn`, `LlmPort`,
  `ModelProvider`, `LlmCapabilities`, and `LlmUnavailable`
  (docs/spec/providers.md, section 12). The package now re-exports
  `package:alteri_one_contracts/alteri_one_contracts.dart`.
- **Breaking change**: `LlmPort.complete` now takes
  `required int maxOutputTokens` instead of `required Budget budget`. `Budget`
  stays a core domain type; only the output cap crosses the provider boundary.
  Pre-1.0, a minor bump covers the break (semver for 0.x).

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.3.0

- Add structured-output conformance scenario 8 (`structuredOutput`): it passes
  an `outputSchema` to `LlmPort.complete` and asserts that the reply text
  parses as a JSON value matching the schema. Requires `alteri_one_provider_api`
  `^0.4.0` for the new `outputSchema` parameter.
- Export the public `structuredOutputSchema` constant scenario 8 uses.

## 0.2.2

- Raise the per-scenario output budget from 128 to 512 tokens: a reasoning model
  spends part of the budget on its reasoning channel, so 128 could end a
  scenario with no tool call at all. No API change.

## 0.2.1

- Loosen the `test` dependency minimum to `^1.32.0` so the package resolves with
  Flutter's pinned `test_api` in the workspace. No API change.

## 0.2.0

- Add `runProviderConformance` and `providerConformanceScenarios`: the provider
  conformance scenarios 1–6 from `docs/spec/providers.md` section 12.4.
  Scenarios 1–6 cover a valid tool call, schema-mismatched arguments, invalid
  JSON arguments, two dependent calls, a request that needs no tool, and a
  large context with tools. Scenario 7 (prompt injection blocked by
  `PolicyGate`) lives in `runtime/core/test` because it needs the core.
- Add `ConformanceTools` with the `echo`, `add`, and `never` tool specs the
  scenarios use.

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

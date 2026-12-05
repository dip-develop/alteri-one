# alteri_one_e2e

> End-to-end tests for the AlteriOne daemon, extensions, and client.

**Status:** pre-alpha, `publish_to: none`. Local-mode end-to-end coverage runs
through M9; remote mode is post-MVP.

## Entry points

- `lib/alteri_one_e2e.dart` — the library barrel and test helpers.
- `test/` — the end-to-end suites; each starts a real daemon with a temporary
  `ALTERIONE_HOME` and a fake `LlmPort`, never a real model or network.

## Tests

```sh
dart test
```

## Documentation

- [Testing](../docs/spec/testing.md)
- [Roadmap](../docs/spec/roadmap.md)

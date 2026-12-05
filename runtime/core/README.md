# alteri_one_core

> The AlteriOne core: run modes, journal, `PolicyGate`, and the HTTP server.

**Status:** pre-alpha, `publish_to: none`. Implemented through M9; the public
API is not stable.

## Entry points

- `lib/alteri_one_core.dart` — the library barrel; the daemon and its domain
  types are imported from here.

## Tests

```sh
dart test
```

## Documentation

- [Architecture](../../docs/spec/architecture.md)
- [Domain and run state](../../docs/spec/domain.md)
- [Roadmap](../../docs/spec/roadmap.md)

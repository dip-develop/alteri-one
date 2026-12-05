# alteri_one_bin

> The `alterione` executable entry point and the `build` command.

**Status:** pre-alpha, `publish_to: none`. Implemented through M9; the public
API is not stable.

## Entry points

- `bin/alterione.dart` — the process entry point; maps streams and the exit
  code to `runAlteriOne`.
- `lib/alteri_one_bin.dart` — the library barrel, including the `build`
  command under `lib/src/build/`.

## Tests

```sh
dart test
```

## Documentation

- [CLI](../../docs/spec/clients-cli.md)
- [Extensions and personal builds](../../docs/spec/extensions.md)
- [Roadmap](../../docs/spec/roadmap.md)

# alteri_one_site

> The [alteri.one](https://alteri.one) website, built with Jaspr server-side rendering.

**Status:** pre-alpha, `publish_to: none`. The home page is rendered on the
server from YAML content and the design tokens, built with the shared pinned
toolchain image (M11).

## Entry points

- `lib/main.server.dart` — the SSR entry point: loads the site bundle and
  runs `SiteApp`.
- `lib/alteri_one_site.dart` — the library barrel: `SiteApp`, `SiteContent`,
  `SiteBundle`, the token CSS renderer, and the site styles.
- `content/*.yaml` — the page content: `features`, `installation`, `links`,
  and `faq`.
- `web/` — static assets (`favicon.svg`, `robots.txt`).

## Tokens

The style sheet reads `packages/design/tokens.yaml` through the pure-Dart
`package:alteri_one_design/tokens.dart` entry point and renders `:root` CSS
custom properties (`--alteri-color-*`, `--alteri-space-*`, and so on). No
colour literal appears outside that block.

## Build and deploy

The site is isolated from the Dart workspace (ADR-0061): it resolves on its
own with the plain Dart SDK (no Flutter).

```sh
# from clients/site: renders index.html and copies web/ (CNAME, favicon, robots)
dart pub get
dart run tool/build_static.dart build/site
```

CI builds it with the shared pinned toolchain image from the repository root:

```sh
docker build --file clients/site/Dockerfile --target export \
  --output type=local,dest=clients/site/build/site .
```

`.github/workflows/pages.yml` runs that image build and publishes
`build/site` to GitHub Pages (`alteri.one`) on a push to main touching the
site or on a manual dispatch (ADR-0059). `.github/workflows/ci.yml` runs the
same build as a smoke job and analyzes and tests the site in the image.

## Tests

```sh
dart test
```

## Documentation

- [Roadmap](../../docs/spec/roadmap.md)
- [Website specification](../../docs/spec/clients-cli.md) (section 21)

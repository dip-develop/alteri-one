# alteri_one_site

> The [alteri.one](https://alteri.one) website, built with Jaspr server-side rendering.

**Status:** pre-alpha, `publish_to: none`. M11 Step 1: the home page is
rendered on the server from YAML content and the design tokens.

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

```sh
# from clients/site: renders index.html and copies web/ (CNAME, favicon, robots)
dart run tool/build_static.dart build/site
```

`.github/workflows/pages.yml` runs the same command and publishes
`build/site` to GitHub Pages (`alteri.one`) on a push to main touching the
site or on a manual dispatch (ADR-0059).

## Tests

```sh
dart test
```

## Documentation

- [Roadmap](../../docs/spec/roadmap.md)
- [Website specification](../../docs/spec/clients-cli.md) (section 21)

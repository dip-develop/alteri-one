# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and versions follow semver;
`melos version` drives releases from conventional commits.

## 0.2.0

- Add `tokens.yaml` as the single source for colour roles, the spacing scale,
  corner radii, and typography sizes and weights.
- Add `AlteriOneTokens`, an immutable `ThemeExtension` generated from
  `tokens.yaml` by a `build_runner` builder, with `copyWith`, `lerp`, and value
  equality.
- Add a pure-Dart entry point, `tokens.dart`, with `TokenSpec` and the renderer
  so the website can use the tokens without Flutter.
- Depend on `material_ui` (the theme types) and `build` (the builder).

## 0.1.0

- **Breaking change**: the minimum Dart SDK is now `^3.14.0` (raised from `^3.13.0`).

## 0.0.1

- Initial scaffold: package metadata, workspace integration, and documentation.
  No functional implementation yet.

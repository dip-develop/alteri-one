# 0061. Site builds from the dart-flavor shared image with standalone resolution

- Status: Accepted
- Date: 2027-01-02

## Context

M11 Step 2 requires the website (`clients/site`) to build from the shared
pinned toolchain image instead of installing a toolchain per project. Two
blockers were recorded on 2026-12-05: no Dart 3.14 image tag existed, and
`clients/site` was a workspace member whose resolution required Flutter because
`clients/app` is a Flutter member.

The external image repo `dip-develop/jaspr-build-image` now publishes the Dart
flavor at `dart-3.14.5-jaspr-0.23.5-tailwind-4.3.0` (`linux/amd64` +
`linux/arm64`). The site declares `sdk: ^3.14.0`, so that tag satisfies its SDK
floor. A Flutter-flavor tag exists too (`flutter-3.50.1-...`) but only for
`linux/amd64`.

Isolating the site from the workspace resolution still left one Flutter
dependency in its graph: the site imports only the pure-Dart
`alteri_one_design/tokens.dart` entry point, but the `alteri_one_design`
package lists `material_ui` (which requires the Flutter SDK) among its
dependencies for its Flutter entry point. `dart pub get` resolves all declared
dependencies, so the plain Dart SDK rejected the path dependency until that
transitive dependency was overridden.

## Decision

`clients/site` builds from
`ghcr.io/dip-develop/jaspr-build-image:dart-3.14.5-jaspr-0.23.5-tailwind-4.3.0`
in both the CI smoke job and the GitHub Pages workflow. The tag encodes every
pin (Dart 3.14.5, `jaspr_cli` 0.23.5, Tailwind CSS CLI 4.3.0), so bumping a
pin changes the tag and cache-busts the build.

`clients/site` is isolated from the Dart workspace: the root `workspace:` list
names `clients/app` instead of `clients/*`, the site drops
`resolution: workspace`, and it depends on `packages/design` by path. To keep
the plain Dart SDK resolution Flutter-free, the site's `pubspec.yaml` overrides
`alteri_one_design`'s Flutter-only `material_ui` dependency with an empty local
shim (`clients/site/tool/pure_override/material_ui`); the site never imports
the Flutter entry point. Because the site is no longer a Melos workspace
member, CI runs the site's own `dart analyze` and `dart test` inside the same
image.

`clients/site/Dockerfile` is a multi-stage build with the repository root as
the build context: it copies `packages/design` and `clients/site`, runs
`dart pub get` and `tool/build_static.dart build/site`, and exports only the
static output through a `scratch` stage.

## Alternatives

- **Use the Flutter-flavor shared image and keep the workspace resolution.**
  Rejected: it ships a toolchain the site does not need, is `amd64`-only, and
  leaves the site coupled to the client's Flutter version.
- **Move `material_ui` to `dev_dependencies` in `packages/design`.** Rejected:
  it changes what every consumer of the public package's Flutter entry point
  must declare directly, which is outside the site's scope.
- **Split the pure-Dart tokens into a separate public package.** Rejected for
  now: it adds a public package and a semver surface; the local override keeps
  the public package unchanged and can be replaced by a split later.
- **Copy the token parser into the site.** Rejected: it duplicates the single
  source (`packages/design`) that section 21 requires.

## Consequences

- The site resolves and builds on the plain Dart SDK; no Flutter is installed
  in the site build.
- The site has its own lock file (gitignored) separate from the workspace lock.
- Site analysis and tests are no longer run by `melos run ci`; CI runs them
  explicitly in the site job.
- The `material_ui` override is a site-local shim; if the site ever imports the
  Flutter entry point it will fail to compile, which is the intended boundary.

# 0059. alteri.one deploys to GitHub Pages from its own workflow

- Status: Accepted
- Date: 2026-12-17

## Context

`docs/spec/clients-cli.md` section 21 fixes only that the website deploys
through its own pipeline, separate from daemon releases, and does not depend on
the core. M11 Step 3 leaves the deploy target to the owner. The domain
`alteri.one` already points at GitHub Pages of the repository (custom domain
with HTTPS), and the site is static: M11 Step 1 built `clients/site` as a
server-rendered Jaspr page with no client bundle and no client-side state.

The planned shared toolchain image (Step 2) is still blocked: there is no
Dart 3.14 tag of `dip-develop/jaspr-build-image`, and resolving the workspace
needs Flutter. `jaspr_builder` is not used, so `jaspr build` does not apply.

## Decision

alteri.one is deployed to GitHub Pages by `.github/workflows/pages.yml`, a
workflow separate from CI and from any daemon release. It runs on a push to
main that touches `clients/site/**`, `packages/design/tokens.yaml`, or the
workflow itself, and on a manual dispatch; it never runs on a pull request.
The build uses the same Flutter toolchain as CI (root `AGENTS.md`), then
`clients/site/tool/build_static.dart` renders the SSR component once to
`build/site/index.html` and copies `web/` (`CNAME` = `alteri.one`,
`favicon.svg`, `robots.txt`) beside it. The output is verified (files present,
the page names AlteriOne, the token CSS variables are in the HTML) before
`upload-pages-artifact` and `deploy-pages` publish it.

## Alternatives

- **Build with the shared pinned toolchain image (M11 Step 2).** Not possible
  yet: no Dart 3.14 tag exists and the workspace resolution needs Flutter; this
  workflow uses the same Flutter action as CI until the image is unblocked,
  and Step 2 replaces the toolchain step then.
- **Deploy through the website's own server or another host.** Rejected: the
  domain and its HTTPS certificate are already configured on GitHub Pages, and
  a static page needs no server.
- **Deploy on pull requests to a preview URL.** Rejected: unreviewed HTML must
  not appear on the project's own domain.
- **`jaspr build` in static mode.** Rejected: `jaspr_builder` (its generator)
  cannot resolve in this workspace (analyzer 12 vs 14); the site has no client
  bundle, so one SSR render is the whole build.

## Consequences

- Pushes to main touching the site republish alteri.one; other changes do not
  trigger a deploy.
- Step 2 replaces the Flutter setup with the shared image without changing the
  generator or the deploy jobs.
- The pages workflow is a new required-context candidate only if the branch
  ruleset is updated by the owner; it does not gate pull requests today.

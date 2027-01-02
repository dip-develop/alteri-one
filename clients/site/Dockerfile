# syntax=docker/dockerfile:1
#
# Builds the static alteri.one site with the shared pinned toolchain image.
# Build context is the repository root so `packages/design` is available:
#   docker build --file clients/site/Dockerfile --target export \
#     --output type=local,dest=clients/site/build/site .
#
# The tag encodes every pin (Dart, jaspr_cli, Tailwind); a version bump
# changes the tag and cache-busts the build.
FROM ghcr.io/dip-develop/jaspr-build-image:dart-3.14.5-jaspr-0.23.5-tailwind-4.3.0 AS build

WORKDIR /src
COPY packages/design ./packages/design
COPY clients/site ./clients/site

WORKDIR /src/clients/site
RUN dart pub get
RUN dart run tool/build_static.dart build/site

FROM scratch AS export
COPY --from=build /src/clients/site/build/site /

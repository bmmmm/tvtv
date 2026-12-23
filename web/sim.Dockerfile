# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the show as WebAssembly for `make sim` (web/site.mk), where no emcc is installed. The
# Linux fonts and objects stay in the image. Context allowlist: .dockerignore. Works with the
# classic builder, no buildx needed. The emsdk version is the pages workflow's EMSDK_VERSION.
FROM emscripten/emsdk:6.0.12 AS build
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends console-setup-linux \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /tvtv
COPY Makefile ./
COPY web/site.mk web/
RUN make fonts/big.psf fonts/small.psf
COPY web/shim.c web/
COPY tools/gen-visuals.sh tools/
COPY src src
COPY slides slides
RUN make build/site/bc101.js

FROM scratch
COPY --from=build /tvtv/build/site/bc101.js /tvtv/build/site/bc101.wasm /

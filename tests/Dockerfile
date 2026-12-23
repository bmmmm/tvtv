# The test box of scripts/check.sh: Debian trixie as on the Pi, the packages, an unprivileged user
# (tests/ctl.bats tells apart what is not ours), and the tree, built once. Every container starts
# from its own copy of it, mtimes kept, so test files running side by side share nothing.
# The context is the tar that check.sh makes from git's file list: no .env, no build outputs.
FROM debian:trixie-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    bats console-setup-linux gcc libc6-dev make openssh-client python3 rsync shellcheck systemd \
  && rm -rf /var/lib/apt/lists/*
# the tree's top is made here: WORKDIR would make it root's
RUN useradd --create-home tv && install -d -o tv -g tv /work

# tv-dispatch and the slides deal in UTF-8, as on the Pi
ENV LANG=C.UTF-8
USER tv
WORKDIR /work
# From here on every layer belongs to one run of scripts/test-image.sh, which removes them by this
# label; those above are the cache that all runs share.
ARG RUN=none
LABEL tvtv-check=$RUN
COPY --chown=tv:tv . .
RUN make -s bc101 tvctl build/preview fonts/big.psf fonts/small.psf

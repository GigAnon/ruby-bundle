ARG BASE_IMAGE=ubuntu:22.04
FROM ${BASE_IMAGE}
ARG ENABLE_YJIT=0
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
# Build deps for CRuby + bundling/verification tools. No ruby, no bison:
# the release tarball ships generated files, and we do not want a host ruby
# in the image that could be picked up by mistake.
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential pkg-config autoconf \
      libssl-dev libyaml-dev libffi-dev zlib1g-dev libcrypt-dev \
      ca-certificates curl xz-utils file patchelf python3 strace \
      util-linux desktop-file-utils git \
 && rm -rf /var/lib/apt/lists/*
# Optional: rustc for YJIT (ENABLE_YJIT=1 ./build.sh)
RUN if [ "$ENABLE_YJIT" = 1 ]; then apt-get update && apt-get install -y --no-install-recommends rustc \
      && rm -rf /var/lib/apt/lists/*; fi

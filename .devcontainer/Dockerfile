# BrickCollider dev container
# Documentation of the build environment; CI (.github/workflows/build.yml) is the real build.
#
# Native linux/arm64 Debian 11 "bullseye": glibc 2.31 + GCC 10 (libstdc++ 6.0.28).
# The TrimUI Brick runs glibc 2.33 + libstdc++ 6.0.28, so anything built here
# runs on the device unmodified -- no cross-compiler needed. On an Apple Silicon
# Mac this runs natively (no emulation).
FROM --platform=linux/arm64 debian:bullseye

ARG DEBIAN_FRONTEND=noninteractive
ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000

# Build tools + SuperCollider build dependencies.
# - portaudio19-dev: scsynth's non-JACK audio backend (ALSA via PortAudio)
# - libjack-jackd2-dev / jackd2: JACK backend, for the Phase 2 "Debian packages" route
# - supercollider-server: reference scsynth 3.11.2 + plugins, built for this exact ABI
# Avahi is disabled in our builds (-DNO_AVAHI=ON), so its -dev package is not needed.
# Debian 11 is end-of-life; its packages live on archive.debian.org (frozen, signed).
RUN printf '%s\n' \
      'deb http://archive.debian.org/debian bullseye main' \
      'deb http://archive.debian.org/debian bullseye-updates main' \
      'deb http://archive.debian.org/debian-security bullseye-security main' \
      > /etc/apt/sources.list \
 && rm -f /etc/apt/sources.list.d/* \
 && echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99archive \
 && echo "jackd2 jackd/tweak_rt_limits boolean false" | debconf-set-selections \
 && apt-get update && apt-get install -y --no-install-recommends \
      build-essential cmake ninja-build git pkg-config ca-certificates curl \
      file patchelf xz-utils zstd binutils less sudo \
      libasound2-dev libsndfile1-dev libfftw3-dev libudev-dev libreadline-dev \
      libncurses-dev portaudio19-dev libjack-jackd2-dev libboost-dev \
      supercollider-server jackd2 \
 && rm -rf /var/lib/apt/lists/*

# Non-root user matching the usual host uid
RUN groupadd --gid $USER_GID $USERNAME \
 && useradd --uid $USER_UID --gid $USER_GID -m -s /bin/bash $USERNAME \
 && echo "$USERNAME ALL=(root) NOPASSWD:ALL" > /etc/sudoers.d/$USERNAME

# Rust (for the Phase 4 control UI). Native aarch64-unknown-linux-gnu target.
ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo PATH=/usr/local/cargo/bin:$PATH
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable \
      --component clippy,rustfmt \
 && chmod -R a+w $RUSTUP_HOME $CARGO_HOME

USER $USERNAME
WORKDIR /workspace

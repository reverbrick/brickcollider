#!/usr/bin/env bash
# NOTE: optional. Builds normally run in GitHub Actions (.github/workflows/build.yml);
# this image documents the same environment for local use if disk space allows.
# Build (if needed) and enter the dev container without VS Code.
#   scripts/dev.sh                 interactive shell
#   scripts/dev.sh <cmd> [args]    run one command, e.g. scripts/dev.sh cargo build --release
set -euo pipefail
cd "$(dirname "$0")/.."
IMAGE=brickcollider-dev
docker build --platform linux/arm64 -t "$IMAGE" .devcontainer >&2
tty=(); [ -t 0 ] && tty=(-it)
exec docker run --rm "${tty[@]}" --platform linux/arm64 \
  -v "$PWD:/workspace" -w /workspace "$IMAGE" "${@:-bash}"

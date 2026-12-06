#!/usr/bin/env bash
# Mac side: download the latest successful CI build and push it to the Brick over adb.
#   scripts/deploy.sh            latest successful run of the "build" workflow on main
#   scripts/deploy.sh <run-id>   a specific run
# Only the artifact (a few MB) touches the Mac; it is deleted after pushing.
set -euo pipefail
REPO=${REPO:-reverbrick/brickcollider}
DEST=${DEST:-/mnt/SDCARD/BrickCollider}
RUN_ID=${1:-$(gh run list -R "$REPO" -w build -b main -s success -L 1 --json databaseId -q '.[0].databaseId')}
[ -n "$RUN_ID" ] || { echo "no successful build run found" >&2; exit 1; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
echo "downloading run $RUN_ID"
gh run download "$RUN_ID" -R "$REPO" -n BrickCollider -D "$TMP"

adb get-state >/dev/null
adb shell "[ -x '$DEST/bc' ] && '$DEST/bc' stop >/dev/null 2>&1; mkdir -p '$DEST'"
adb push "$TMP/BrickCollider/." "$DEST/" | tail -1
PAK=/mnt/SDCARD/Tools/tg5040/BrickCollider.pak
adb shell "chmod +x '$DEST/bc' '$DEST'/bin/* 2>/dev/null; mkdir -p '$PAK' && cp '$DEST/BrickCollider.pak/launch.sh' '$PAK/' && chmod +x '$PAK/launch.sh'; cat '$DEST/VERSION.txt'"
echo "deployed to $DEST   try: adb shell $DEST/bc start && adb shell $DEST/bc tone 440"

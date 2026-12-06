#!/usr/bin/env bash
# Fast patch loop, Mac -> Brick in seconds: no CI, no audio or UI restart.
#   scripts/push-synth.sh patches/foo.scd [patch]   compile with sclang, push, play <patch>
#   scripts/push-synth.sh foo.scsyndef [patch]      push an already compiled def
# A .scd file writes its SynthDefs with .writeDefFile(thisProcess.argv[0]) (see
# examples/tests/synthdefs.scd). A knob layout <name>.map next to the source is pushed too.
# The running bcknobs (bc ui / bc knobs) notices within ~0.3 s, loads the def and swaps
# the synth, keeping knob values for controls with the same name.
set -euo pipefail
SRC=${1:?usage: push-synth.sh <file.scd|file.scsyndef> [patch-name]}
DEST=${DEST:-/mnt/SDCARD/BrickCollider/synthdefs}
SCLANG=${SCLANG:-/Applications/SuperCollider.app/Contents/MacOS/sclang}
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

case "$SRC" in
  *.scd)
    [ -x "$SCLANG" ] || { echo "sclang not found at $SCLANG (set SCLANG=...)" >&2; exit 1; }
    "$SCLANG" "$SRC" "$TMP" >"$TMP/sclang.log" 2>&1 & pid=$!
    for _ in $(seq 120); do kill -0 $pid 2>/dev/null || break; sleep 0.5; done
    kill $pid 2>/dev/null && { echo "sclang timed out" >&2; cat "$TMP/sclang.log" >&2; exit 1; } || true
    ls "$TMP"/*.scsyndef >/dev/null 2>&1 || { echo "no SynthDefs written:" >&2; grep -iE "error|fail" -A3 "$TMP/sclang.log" >&2 || cat "$TMP/sclang.log" >&2; exit 1; }
    ;;
  *.scsyndef) cp "$SRC" "$TMP/" ;;
  *) echo "expected .scd or .scsyndef" >&2; exit 2 ;;
esac

defs=("$TMP"/*.scsyndef)
names=(); for d in "${defs[@]}"; do n=$(basename "$d" .scsyndef); names+=("$n")
  m="$(dirname "$SRC")/$n.map"; [ -f "$m" ] && cp "$m" "$TMP/"; done
PATCH=${2:-}
if [ -z "$PATCH" ]; then
  [ ${#names[@]} -eq 1 ] && PATCH=${names[0]} || { echo "several defs (${names[*]}): name the patch to play" >&2; PATCH=; }
fi

adb push "$TMP"/*.scsyndef $(ls "$TMP"/*.map 2>/dev/null) "$DEST/" >/dev/null 2>&1
files=""; for f in "$TMP"/*.scsyndef "$TMP"/*.map; do [ -e "$f" ] && files="$files '$DEST/$(basename "$f")'"; done
adb shell "touch $files; ${PATCH:+mkdir -p /tmp/brickcollider; echo '$PATCH' > /tmp/brickcollider/patch}"
echo "pushed: ${names[*]}${PATCH:+   playing: $PATCH}"
if [ -n "$PATCH" ]; then sleep 0.8; adb shell "grep -E 'reload' /tmp/brickcollider/bcknobs.log | tail -1"; fi

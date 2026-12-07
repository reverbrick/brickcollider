#!/usr/bin/env bash
# Fast patch loop, Mac -> Brick in seconds: no CI, no audio or UI restart, no
# SuperCollider on the Mac.
#   scripts/push-synth.sh patches/foo.scd [patch]   push the source (and foo.map); the
#                                                   Brick compiles it and plays <patch>
#   scripts/push-synth.sh foo.scsyndef [patch]      push an already compiled def
# The running bcknobs (BrickCollider from Tools, or bc ui) notices the new source within
# ~0.3 s, compiles it with the bundled sclang (a few seconds, sound keeps playing) and
# swaps the synth, keeping knob values for controls with the same name. Errors are shown
# on the PATCHES panel and printed here.
set -euo pipefail
SRC=${1:?usage: push-synth.sh <file.scd|file.scsyndef> [patch-name]}
B=${BUNDLE:-/mnt/SDCARD/BrickCollider}
LOG=/tmp/brickcollider/bcknobs.log

case "$SRC" in
  *.scd)
    name=$(basename "$SRC" .scd); PATCH=${2:-$name}
    map="$(dirname "$SRC")/$name.map"
    adb push "$SRC" $( [ -f "$map" ] && echo "$map" ) "$B/patches/" >/dev/null
    start=$(adb shell "wc -l < $LOG 2>/dev/null || echo 0" | tr -d '\r ')
    adb shell "touch '$B/patches/$name.scd'; mkdir -p /tmp/brickcollider; echo '$PATCH' > /tmp/brickcollider/patch"
    echo "pushed $name.scd$( [ -f "$map" ] && echo " + $name.map" ); compiling on the Brick..."
    adb shell pidof bcknobs >/dev/null || { echo "BrickCollider is not running: it compiles when next started and the patch is loaded" >&2; exit 1; }
    for i in $(seq 140); do  # up to ~70 s
      out=$(adb shell "tail -n +$((start + 1)) $LOG 2>/dev/null" | tr -d '\r')
      # bcknobs checks sources every 0.3 s: no "compiling" after ~3 s = nothing changed
      if [ "$i" -ge 6 ] && ! echo "$out" | grep -qE "^compil(ing|ed) $name|^compile $name failed"; then
        echo "nothing changed: $name is already compiled from this source${PATCH:+ (playing $PATCH)}"; exit 0
      fi
      if echo "$out" | grep -qE "^compiled $name |^compile $name failed"; then
        echo "$out" | grep -E "^compiled $name |^compile $name failed" | cut -c1-300
        echo "$out" | grep -q "^compile $name failed" && exit 1
        sleep 0.8; adb shell "grep -E '^reloaded' $LOG | tail -1" | cut -c1-120
        exit 0
      fi
      sleep 0.5
    done
    echo "no compile result yet: is BrickCollider running? (log: adb shell cat $LOG)" >&2; exit 1
    ;;
  *.scsyndef)
    name=$(basename "$SRC" .scsyndef); PATCH=${2:-$name}
    map="$(dirname "$SRC")/$name.map"
    adb push "$SRC" $( [ -f "$map" ] && echo "$map" ) "$B/synthdefs/" >/dev/null
    adb shell "touch '$B/synthdefs/$name.scsyndef'; mkdir -p /tmp/brickcollider; echo '$PATCH' > /tmp/brickcollider/patch"
    echo "pushed $name.scsyndef   playing: $PATCH"
    sleep 0.8; adb shell "grep -E '^reloaded' $LOG | tail -1" | cut -c1-120
    ;;
  *) echo "expected .scd or .scsyndef" >&2; exit 2 ;;
esac

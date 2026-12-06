#!/usr/bin/env bash
# Phase 3: buffer-size sweep on the Brick (host side, over adb).
#   scripts/phase3-sweep.sh [seconds-per-setting] [extra-sines]
# For each period x nperiods: restart jackd+scsynth, play the test tone (+ optional
# quiet extra sines as DSP load), wait, then record xruns and scsynth CPU.
set -uo pipefail
SECS=${1:-60}; EXTRA=${2:-0}
B=/mnt/SDCARD/BrickCollider/bc
OSC=/mnt/SDCARD/BrickCollider/bin/oscsend
SETTINGS=${SETTINGS:-"512x3 256x3 256x2 128x3 128x2 64x3 64x2 32x3"}
printf '%-8s %-8s %-7s %-9s %-9s %-6s %s\n' setting latency xruns avgCPU% peakCPU% synths note
for s in $SETTINGS; do
  P=${s%x*}; N=${s#*x}
  adb shell "$B stop" >/dev/null 2>&1
  out=$(adb shell "$B start $P $N" 2>&1)
  if ! grep -q running <<<"$out"; then
    printf '%-8s %-8s %s\n' "$s" - "START FAILED: $(tr '\n' ' ' <<<"$out" | tail -c 200)"; continue
  fi
  adb shell "$B tone 440 0.05" >/dev/null
  for i in $(seq 1 "$EXTRA"); do  # quiet detuned sines as load
    adb shell "$OSC 57110 /s_new siiisfsf bc_sine $((2000+i)) 0 0 freq $((200+i*7)) amp 0.001" >/dev/null
  done
  sleep 3; adb shell "grep -ci xrun /tmp/brickcollider/jackd.log" > /tmp/bc_x0 2>/dev/null
  sleep "$SECS"
  st=$(adb shell "$OSC -w 500 57110 /status ''" 2>/dev/null)
  x=$(adb shell "grep -ci xrun /tmp/brickcollider/jackd.log" 2>/dev/null | tr -d '\r')
  read -r _ _ _ syn _ _ avg peak _ <<<"$st"
  printf '%-8s %-8s %-7s %-9s %-9s %-6s\n' "$s" "$((P*N*1000/48000))ms" "${x:-?}" "${avg:-?}" "${peak:-?}" "${syn:-?}"
done
adb shell "$B stop" >/dev/null 2>&1

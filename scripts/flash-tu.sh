#!/usr/bin/env bash
# Mac side: download the latest BrickBridge firmware from CI and flash the Temps Utile.
#   scripts/flash-tu.sh            latest successful run of the "build" workflow on main
#   scripts/flash-tu.sh <run-id>   a specific run
#   scripts/flash-tu.sh file.hex   a local file (e.g. the stock firmware, to go back)
# Needs teensy_loader_cli (brew install teensy_loader_cli). Connect the Teensy's USB
# socket (on the back of the module) to the Mac. The rack can stay powered only if
# the Teensy's VIN-VUSB trace is cut; otherwise power the module from USB alone.
set -euo pipefail
REPO=${REPO:-reverbrick/brickcollider}
command -v teensy_loader_cli >/dev/null || { echo "install it first: brew install teensy_loader_cli" >&2; exit 1; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
if [ -f "${1:-}" ]; then
  HEX=$1
else
  RUN_ID=${1:-$(gh run list -R "$REPO" -w build -b main -s success -L 1 --json databaseId -q '.[0].databaseId')}
  [ -n "$RUN_ID" ] || { echo "no successful build run found" >&2; exit 1; }
  echo "downloading run $RUN_ID"
  gh run download "$RUN_ID" -R "$REPO" -n brickbridge-tu -D "$TMP"
  HEX=$TMP/brickbridge-tu.hex
fi

echo "flashing $HEX"
echo "if nothing happens within a few seconds, press the white button on the Teensy"
# -s: soft reboot through USB serial (the stock and BrickBridge firmwares both have it)
teensy_loader_cli --mcu=mk20dx256 -w -s -v "$HEX"
echo "done: the module restarts. Long press the right encoder > Apps to switch between BrickBridge and 6xclocks."

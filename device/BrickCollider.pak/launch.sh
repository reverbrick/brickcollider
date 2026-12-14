#!/bin/sh
# NextUI Tools pak: BrickCollider performance screen.
# NextUI exits while a pak runs, so the screen and buttons are ours.
# Controller buttons 1-4 per patch map (default 1 = PLAY, 2 = FREEZE; Brick A/B = buttons 1/2),
# L1/R1 = page, SELECT+START = quit back to NextUI.
D=/mnt/SDCARD/BrickCollider
# Optional add-on: the PicoCalc sclang terminal (picocalc-sclang-terminal repo), if
# installed. Started in the background once scsynth runs, stopped on quit.
PICOTERM=/mnt/SDCARD/picoterm/picoterm.sh
"$D/bc" stop >/dev/null 2>&1
"$D/bc" start 128 3 --perf >/tmp/brickcollider-pak.log 2>&1 || exit 1
[ -x "$PICOTERM" ] && "$PICOTERM" start >/tmp/picoterm-pak.log 2>&1 &
"$D/bc" ui
[ -x "$PICOTERM" ] && "$PICOTERM" stop >>/tmp/picoterm-pak.log 2>&1
"$D/bc" stop >>/tmp/brickcollider-pak.log 2>&1

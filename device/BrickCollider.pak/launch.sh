#!/bin/sh
# NextUI Tools pak: BrickCollider performance screen.
# NextUI exits while a pak runs, so the screen and buttons are ours.
# A = PLAY, B = FREEZE, L1/R1 = page, SELECT+START = quit back to NextUI.
D=/mnt/SDCARD/BrickCollider
"$D/bc" stop >/dev/null 2>&1
"$D/bc" start 128 3 --perf >/tmp/brickcollider-pak.log 2>&1 || exit 1
"$D/bc" ui
"$D/bc" stop >>/tmp/brickcollider-pak.log 2>&1

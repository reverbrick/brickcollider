# BrickCollider

A standalone SuperCollider instrument on the TrimUI Brick (Allwinner A133, 4x Cortex-A53, Tina Linux / glibc 2.33, running NextUI).
SuperCollider (`scsynth`) does all the audio. A minimal Rust UI on the Brick will show a 4x4 grid of parameters played from a 16-knob USB MIDI controller (14-bit CC), with PLAY/FREEZE/PAGE on the Brick's buttons, and will control scsynth over OSC.

## Status

| Phase | State |
|---|---|
| 1. Hardware investigation | done: [docs/phase1-hardware.md](docs/phase1-hardware.md) |
| 2. scsynth feasibility | done: native audio confirmed by ear: [docs/phase2-3-audio.md](docs/phase2-3-audio.md) |
| 3. Audio proof | done: buffer sweep, load, governor, and a clean 30-min stability run (0 xruns) |
| 4. Control UI (Rust, MIDI knobs → OSC) | in progress: knobs work by ear; 4x4 grid + buttons deployed, waiting for a device test; hot-reloaded patches work ([docs/phase4/](docs/phase4/README.md)) |

## How builds work

Nothing is compiled on the Mac or on the Brick.

- **CI** ([.github/workflows/build.yml](.github/workflows/build.yml)) runs on GitHub's arm64 runners inside `debian:bullseye`. Debian 11 has glibc 2.31 and GCC 10's libstdc++, the same runtime the Brick has or older, so the output runs on the device unmodified. It uploads an SD-card-ready `BrickCollider/` folder as an artifact, plus a release zip for `v*` tags.
- **Deploy** ([scripts/deploy.sh](scripts/deploy.sh)) downloads the latest artifact with `gh` and pushes it to `/mnt/SDCARD/BrickCollider` with `adb`.
- **Local container** ([.devcontainer/](.devcontainer/)) describes the same environment for VS Code or `scripts/dev.sh`. It's optional and needs a few GB of disk.

## On the device

```bash
scripts/deploy.sh
```

```bash
adb shell /mnt/SDCARD/BrickCollider/bc start 256 3
```

```bash
adb shell /mnt/SDCARD/BrickCollider/bc tone 440
```

```bash
adb shell /mnt/SDCARD/BrickCollider/bc status
```

```bash
adb shell /mnt/SDCARD/BrickCollider/bc stop
```

`bc start [period] [nperiods] [rate]` starts `jackd` directly on `hw:0,0`, bypassing the system's dmix mixer and its roughly 170 ms of buffering. It then starts `scsynth` on UDP port 57110 and loads the test SynthDef. Logs go to `/tmp/brickcollider/`.

## Performance screen

On the Brick, open **Tools → BrickCollider** (installed by `scripts/deploy.sh`). This starts audio and shows a 4x4 grid of the patch's parameters, played from the 16-knob controller:

- A tile's bar is dim until its knob picks up the current value. A white marker shows where the knob physically is.
- The controller's 4 buttons drive patch controls set in the patch's `.map` (default: 1 = PLAY, 2 = FREEZE). The Brick's **A**/**B** act as buttons 1/2, **L1/R1** change page, and **SELECT+START** quits (stops audio).
- **SELECT** opens the PROGRAMS page: 16 stored sounds in `BrickCollider/programs/NN.prog` (patch name + values, plain text). Move a knob to pick a cell, **A** loads it, **START** twice stores the current sound there, **L1/R1** step through stored programs, and **B** or **SELECT** goes back. A program of another patch switches the patch, without restarting audio. Loaded values are picked up like after a page change, so nothing jumps under your hands.

Over adb, `bc ui` does the same, and `bc knobs` runs the knobs without the screen.

## Fast patch loop (no CI)

```bash
scripts/push-synth.sh path/to/patch.scd
```

This compiles the SynthDefs with headless `sclang` from SuperCollider.app on the Mac, pushes them (plus `<name>.map`, if present) to the Brick, and switches to the patch. The running `bcknobs` swaps the synth in about a second, without restarting audio or the screen, and keeps knob values for controls with the same name. A `.scd` writes its defs with `.writeDefFile(thisProcess.argv[0])`. A `<name>.map` lists control names in knob order, with `-` for an empty knob and `@page NAME` to start a named page (any number of pages, so a 100-parameter drone is just a longer map). After a name, a hint sets the screen label: `:A/B/C` names the choices (the knob range split evenly), `:1..16` a whole number, `:tuning`, `:step` (palette note) and `:slot` (palette slot and its note). The map also takes button assignments such as `b1=play b2=freeze b3=t_mutate:trig b4=fill:hold` (modes: toggle (default), hold, trig). Without a map, knobs follow the SynthDef's control order. Patches live in [patches/](patches/); [bc_drift](patches/bc_drift.scd) uses all 16 knobs and 4 buttons. [bc_perf](patches/bc_perf.scd), the default patch, is indexed sequencing in the spirit of the ER-101: a palette of 16 pitches in a custom tuning (`@tuning` lines in its map: ratios or cents, plus FREE), and a 16-step sequence whose steps name palette slots. Four tracks call either one by index and reorder it with stride, permutation, ping-pong, accumulation and random walks against euclidean rhythms. The original bc_perf voice is its lead. 128 controls on eight pages: MAIN, PALETTE, SEQUENCE, RHYTHM, INDEX, MOTION, SOUND, MIX. CI is for releases and Rust changes.

## Layout

```
device/bc               on-device control script (busybox sh)
tools/oscsend.c         minimal OSC sender (the Brick has no sclang or python)
tools/mksynthdef.py     writes SynthDefs in binary SCgf v2 format, without sclang
scripts/bundle-debian.sh  CI: collect scsynth, jackd, plugins, and the libs the Brick lacks
scripts/check-abi.sh    CI: fail if anything needs glibc > 2.33 or GLIBCXX > 3.4.28
scripts/deploy.sh       Mac: download the CI artifact and adb push it (also installs the Tools pak)
scripts/push-synth.sh   Mac: compile a patch with sclang and hot-swap it on the Brick
knobs/                  bcknobs (Rust, std only): MIDI knobs -> OSC, 4x4 grid on /dev/fb0, hot reload
device/BrickCollider.pak  NextUI Tools launcher
docs/                   phase reports and raw command output
```

## Device notes

- The SD card is exFAT, so the bundle has no symlinks: libraries are copied under their soname.
- Background processes started over adb need `start-stop-daemon -b`; `nohup` and `setsid` don't survive the adb session ending.
- PORTS.pak rewrites the first line of any file you launch through it. Never launch binaries from the NextUI file browser.

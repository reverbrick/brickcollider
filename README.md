# BrickCollider

A standalone SuperCollider instrument on the TrimUI Brick (Allwinner A133, 4x Cortex-A53, Tina Linux / glibc 2.33, running NextUI).
SuperCollider (`scsynth`) does all the audio. A minimal Rust UI on the Brick will show a 4x4 grid of parameters played from a 16-knob USB MIDI controller (14-bit CC), with PLAY/FREEZE/PAGE on the Brick's buttons, and will control scsynth over OSC.

## Status

| Phase | State |
|---|---|
| 1. Hardware investigation | done: [docs/phase1-hardware.md](docs/phase1-hardware.md) |
| 2. scsynth feasibility | done: native audio confirmed by ear: [docs/phase2-3-audio.md](docs/phase2-3-audio.md) |
| 3. Audio proof | buffer sweep, load and governor tests done; 30-min stability run postponed |
| 4. Control UI (Rust, MIDI knobs → OSC) | next; design in [docs/phase2-3-audio.md](docs/phase2-3-audio.md#phase-4-design-agreed-not-started) |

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

## Layout

```
device/bc               on-device control script (busybox sh)
tools/oscsend.c         minimal OSC sender (the Brick has no sclang or python)
tools/mksynthdef.py     writes SynthDefs in binary SCgf v2 format, without sclang
scripts/bundle-debian.sh  CI: collect scsynth, jackd, plugins, and the libs the Brick lacks
scripts/check-abi.sh    CI: fail if anything needs glibc > 2.33 or GLIBCXX > 3.4.28
scripts/deploy.sh       Mac: download the CI artifact and adb push it
docs/                   phase reports and raw command output
```

## Device notes

- The SD card is exFAT, so the bundle has no symlinks: libraries are copied under their soname.
- Background processes started over adb need `start-stop-daemon -b`; `nohup` and `setsid` don't survive the adb session ending.
- PORTS.pak rewrites the first line of any file you launch through it. Never launch binaries from the NextUI file browser.

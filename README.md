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
- The controller's 4 buttons drive patch controls set in the patch's `.map` (default: 1 = PLAY, 2 = FREEZE). **L1/R1** change page, and **SELECT+START** quits (stops audio).
- **Without the controller**, tracker style (as in LSDJ or the M8): the **d-pad** moves a cyan cursor over the cells; **A held + left/right** changes the value under it by one step (one choice for lists, whole numbers, tunings, notes and MOD destinations, else 2%), **A held + up/down** by a big step (4 choices or 10%); **X** held as well makes steps finer. **B held + A** resets the value to its default. **START** plays/stops (the patch's play button). **SELECT** held is the shift: **SELECT + A/B/X/Y** are the patch's buttons 1–4 (held as long as you hold them), **SELECT + left/right** change page. A controller knob picks a changed value up again before it moves it.
- **X** held = FINE: knobs move their value at a tenth of the speed. **Y** starts/stops recording the output to `BrickCollider/recordings/rec-NNN.wav` (24-bit stereo, written by scsynth).
- **SELECT** opens **SETS**: the playing patch's 16 sets of values. Turning knob n morphs from the current sound towards set n (turn further for more), the **d-pad** or a knob picks a set, **A** loads it outright, **START** twice stores the current sound there, and **L1/R1** glide to the previous/next stored set over the SYS morph time. **X** switches to **PATCHES**, a list of every installed patch (no limit; new patches appear on their own) with a panel showing the selected one's knobs, pages, buttons and stored sets. **D-pad** up/down moves (held: repeats), left/right a page, knob 1 scrolls the whole list, **A** loads the patch with its last used set and shows its sets, **L1/R1** load the previous/next patch. **B** or **SELECT** goes back. Sets are plain text in `BrickCollider/programs/<patch>/` (`NN.prog` is set NN, `patch.txt` the last used set); BrickCollider starts in the last used patch (`programs/last.txt`) and set. Folders from the older 16-slot layout are moved over by patch name at the first start (a second slot of the same patch adds its sets to the free ones; anything that doesn't fit goes to `programs/trash/`). **Patches from source**: every `.scd` in `BrickCollider/patches/` (copy one onto the SD card, with its `.map`) is in the list. One that is not compiled yet is tagged NEW, one whose source or map changed CHANGED; **A** (or L1/R1) compiles it with the bundled headless sclang 3.11.2, then loads it. It takes 3–6 s and the sound keeps playing. A failed compile is tagged ERROR and the panel shows sclang's error lines. Compiled defs go to `synthdefs/` with a `.stamp` holding a hash of the source they came from, so nothing is rebuilt until the text changes; CI compiles and stamps the bundled patches with the same sclang. The list widget (`knobs/src/browser.rs`) is generic, for file lists such as samples and recordings later.
- After the patch's own pages, every patch gets two of bcknobs' own. **MOD**: 4 modulators (shape SINE/TRI/RAMP/SQR/S&H/DRIFT, rate 0.01–5 Hz, depth ±, destination = any of the patch's parameters by name), shown as a cyan marker on the target's bar. **SYS**: clock in (INT, or EXT = follow MIDI clock and start/stop), MIDI clock out, MIDI notes out (tracks on channels 1–3, percussion on 10, pitch bend ±2 for microtonal tunings), the glide time and LEVEL, the instrument's own volume in dB (−30 = off … 0 … +12, applied after the patch by `bc_master`, with a limiter so the boost doesn't clip). The Brick's volume buttons are the system volume: they step the codec's hardware volume (shown as VOL in the header), which NextUI's volume keys don't reach while BrickCollider runs; it starts from whatever level NextUI left. SYS is kept in `programs/system.txt`. MIDI goes to and from every MIDI device other than the knob controller.

Over adb, `bc ui` does the same, and `bc knobs` runs the knobs without the screen.

## Fast patch loop (no CI)

```bash
scripts/push-synth.sh path/to/patch.scd
```

This pushes the source (plus `<name>.map`, if present) to `BrickCollider/patches/` and switches to the patch; no SuperCollider is needed on the Mac. The running `bcknobs` compiles it with the bundled headless sclang (3–6 s, sound keeps playing; COMPILING shows in the header), prints the result or sclang's errors, and swaps the synth in about a second, without restarting audio or the screen, and keeps knob values for controls with the same name. A `.scd` writes its defs with `.writeDefFile(thisProcess.argv[0])`. A `<name>.map` lists control names in knob order, with `-` for an empty knob and `@page NAME` to start a named page (any number of pages, so a 100-parameter drone is just a longer map). After a name, a hint sets the screen label: `:A/B/C` names the choices (the knob range split evenly), `:1..16` a whole number, `:exp:LO:HI` an exponential range, `:bi` a value around zero, `:tuning`, `:step` (palette note) and `:slot` (palette slot and its note). The map also takes button assignments such as `b1=play b2=freeze b3=t_mutate:trig b4=fill:hold` (modes: toggle (default), hold, trig). Without a map, knobs follow the SynthDef's control order. Patches live in [patches/](patches/); [bc_drift](patches/bc_drift.scd) uses all 16 knobs and 4 buttons. [bc_perf](patches/bc_perf.scd), the default patch, is indexed sequencing in the spirit of the ER-101: a palette of 16 pitches in a custom tuning (`@tuning` lines in its map: ratios or cents, plus FREE), and a 16-step sequence whose steps name palette slots. Four tracks call either one by index and reorder it with stride, permutation, ping-pong, accumulation and random walks against euclidean rhythms. Each step also has a second value (STEP-B, routed per track to accent, tone, decay, send or pan) and a gate length or ratchet (GATE). Tracks can play chords, steer each other (FOLLOW shifts a track's index by another's note) and a slow PROCESS arc grows density, permutation or both over 1–30 minutes. The original bc_perf voice is its lead. 180 controls on twelve pages: MAIN, PALETTE, SEQUENCE, STEP-B, GATE, RHYTHM, INDEX, MOTION, VOICE, SOUND, MIX, PROCESS. CI is for releases and Rust changes.

## Layout

```
device/bc               on-device control script (busybox sh)
tools/oscsend.c         minimal OSC sender (the Brick has no python)
tools/mksynthdef.py     writes SynthDefs in binary SCgf v2 format, without sclang
scripts/bundle-debian.sh  CI: collect scsynth, jackd, plugins, and the libs the Brick lacks
scripts/check-abi.sh    CI: fail if anything needs glibc > 2.33 or GLIBCXX > 3.4.28
scripts/deploy.sh       Mac: download the CI artifact and adb push it (also installs the Tools pak)
scripts/push-synth.sh   Mac: push a patch source; the Brick compiles and hot-swaps it
knobs/                  bcknobs (Rust, std only): MIDI knobs -> OSC, 4x4 grid on /dev/fb0, hot reload
device/BrickCollider.pak  NextUI Tools launcher
docs/                   phase reports and raw command output
```

## Device notes

- The SD card is exFAT, so the bundle has no symlinks: libraries are copied under their soname.
- Background processes started over adb need `start-stop-daemon -b`; `nohup` and `setsid` don't survive the adb session ending.
- PORTS.pak rewrites the first line of any file you launch through it. Never launch binaries from the NextUI file browser.

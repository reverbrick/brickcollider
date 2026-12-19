# BrickCollider

**A pocket SuperCollider instrument for the TrimUI Brick.** It runs real `scsynth` natively on the handheld with low-latency JACK audio. A small Rust front end shows each patch as pages of 16 parameters. You play it with a 16-knob USB MIDI controller or with the Brick's own d-pad and buttons, tracker style.

![The PALETTE page of bc_perf: 16 pitches in just intonation](docs/screens/palette.png)

- **Real SuperCollider on a handheld.** `scsynth` 3.11.2 runs on the Brick's Allwinner A133 (4× Cortex-A53) through `jackd` directly on the codec, with no system mixer in the way. It ran 30 minutes at 48 kHz, 128-frame periods, with 0 xruns.
- **Patches compile on the device.** Copy a `.scd` file to the SD card and pick it in the patch list. The bundled headless `sclang` compiles it in a few seconds while the sound keeps playing. Nothing is rebuilt until the source changes.
- **Hot reload from the Mac.** `scripts/push-synth.sh patch.scd` pushes, compiles and swaps the synth in about 5 s, and keeps the knob values.
- **Any number of parameters.** A patch's `.map` lays its controls out on named pages of 16. bc_perf has 180 controls on 12 pages.
- **Sets and morphing.** Every patch has 16 stored sets. A knob morphs from the current sound towards a set, and L1/R1 glide between sets.
- **Built-in modulation and sync.** Each patch gets 4 LFOs that can target any of its parameters by name. There's also MIDI clock in and out, and MIDI notes out with microtonal pitch bend.
- **Recording.** Y records the output to a 24-bit WAV on the SD card.
- **Microtonal throughout.** The patches share tuning tables (just intonation, 12-TET, Bohlen–Pierce and others, or your own ratios and cents) and show pitches as notes with cents.
- **Nothing to install on the Mac but `adb` and `gh`.** Everything is built in GitHub Actions for the Brick's exact runtime.

## Screens

| | |
|---|---|
| ![MAIN page of bc_perf, with the d-pad cursor on TEMPO](docs/screens/main.png) | ![SEQUENCE page: 16 steps that call palette slots](docs/screens/sequence.png) |
| **The grid.** Each page shows 16 parameters, one per knob. The cyan frame is the d-pad cursor. The header shows the page, the patch's four buttons (lit when on) and the MIDI status. | **Labels that mean something.** Hints in the `.map` show notes with cents, palette slots, choice names, whole numbers and tunings instead of 0–1. |
| ![PATCHES: a list of every installed patch with a detail panel](docs/screens/patches.png) | ![SETS: the playing patch's 16 stored sets](docs/screens/sets.png) |
| **PATCHES.** Every installed or source patch, with no limit. The panel shows the selected patch's size, buttons and stored sets. Tags mark the PLAYING patch and ones that are NEW, CHANGED, COMPILING or have an ERROR. | **SETS.** The 16 stored sets of the playing patch. Turn knob *n* to morph towards set *n*, press A to load one, or press START twice to store one. |
| ![MOD: four LFOs per patch](docs/screens/mod.png) | ![SYS: clock, MIDI out, morph time and level](docs/screens/sys.png) |
| **MOD.** Every patch gets 4 modulators (SINE, TRI, RAMP, SQR, S&H, DRIFT). A modulator can target any of the patch's parameters, and its target shows a cyan marker on the bar. | **SYS.** Clock source (INT or EXT MIDI clock), MIDI clock and notes out, morph/glide time, and LEVEL, the instrument's own volume. |

## Getting started

You need a TrimUI Brick running [NextUI](https://github.com/LoveRetro/NextUI), connected over USB with adb enabled. On the Mac you need `adb` and the GitHub CLI `gh`.

```bash
scripts/deploy.sh
```

This downloads the latest CI build and pushes it to `/mnt/SDCARD/BrickCollider`. It also installs **Tools → BrickCollider** in NextUI. To install by hand instead, take a release zip (built for `v*` tags), which holds the same folder:
1. Unzip it into the SD card root.
2. Copy `BrickCollider/BrickCollider.pak` to `Tools/tg5040/`.

On the Brick, open **Tools → BrickCollider**. Audio starts and the last used patch and set come up. **SELECT + START** quits and stops the audio.

## Playing

### With the knob controller

This is built around a 16-knob 14-bit USB MIDI controller (an OpenDeck "pico_pe" from Shantea Controls; see [docs/phase4](docs/phase4/README.md)). Any controller that sends CC 0–15 with 14-bit LSBs on CC 32–47 behaves the same way.

- **Knobs 1–16** are the 16 cells of the page. A cell's bar stays dim until the knob reaches the stored value, so nothing jumps. A white marker shows where the knob physically is.
- The controller's **4 buttons** are the patch's buttons, set in its `.map` (bc_perf: PLAY, FREEZE, MUTATE, FILL).
- **L1 / R1** change page. Hold **X** for FINE, which moves values at a tenth of the speed.

### Without a controller (tracker style)

The Brick on its own uses the conventions of LSDJ and the Dirtywave M8:

| Input | Action |
|---|---|
| **D-pad** | Show the cursor and move it between cells |
| **A held + left / right** | Change the value by one step (one choice, note or whole number, otherwise 2%) |
| **A held + up / down** | Big step (4 choices or 10%) |
| **+ X held** | Finer steps |
| **B held + A** | Reset the value to its default |
| **START** | Play / stop (the patch's play button) |
| **SELECT + A / B / X / Y** | The patch's buttons 1–4, held for as long as you hold them |
| **SELECT + left / right** | Previous / next page |
| **Y** | Start / stop recording to `BrickCollider/recordings/rec-NNN.wav` |
| **Volume buttons** | System volume (the codec's hardware volume, shown as VOL in the header) |

When a controller is connected too, a knob picks up a value changed on the Brick before it moves it.

### SETS and PATCHES

**SELECT** opens SETS:
- **D-pad** or a knob picks a set. **A** loads it, and **START** pressed twice stores the current sound there.
- **L1 / R1** glide to the previous / next stored set over the SYS morph time.
- **X** switches to PATCHES.

In PATCHES:
- **D-pad up / down** moves the selection (hold to repeat), **left / right** moves a page, and knob 1 scrolls the whole list.
- **A** loads the selected patch with its last used set. **L1 / R1** load the previous / next patch.
- **B** or **SELECT** goes back.

## Patches

Fifteen original patches are included. All use core UGens only, so there are no extra plugins and no sample files. Most draw pitches from a shared palette in the current tuning.

| Patch | |
|---|---|
| [bc_perf](patches/bc_perf.scd) | The default. Indexed sequencing in the spirit of the ER-101:<br>• a palette of 16 pitches in a custom tuning, and 16 steps that call palette slots;<br>• four tracks reorder them with stride, permutation, ping-pong and random walks against euclidean rhythms;<br>• per-step accents and ratchets, chords, tracks that steer each other;<br>• a slow PROCESS arc over 1–30 minutes.<br>180 controls. |
| [bc_acid](patches/bc_acid.scd) | Monophonic resonant bass sequencer with per-step accent and slide |
| [bc_arp](patches/bc_arp.scd) | Pulse arpeggiator of two interlocking voices reading one palette |
| [bc_chaos](patches/bc_chaos.scd) | A voice played by chaotic systems: Lorenz attractors bend pitch and timbre |
| [bc_drift](patches/bc_drift.scd) | Generative 16-step dub voice, drone and kick with ping-pong delay |
| [bc_drone](patches/bc_drone.scd) | Deep, slowly evolving drone of eight voices |
| [bc_euclid](patches/bc_euclid.scd) | Six-voice synthesized drum machine, each voice its own euclidean loop |
| [bc_fm](patches/bc_fm.scd) | Four-operator FM, drone chord or slow generative melody |
| [bc_grain](patches/bc_grain.scd) | Granular cloud of synthesized grains |
| [bc_mod](patches/bc_mod.scd) | West-coast voice: complex oscillator, wavefolder, low-pass gate |
| [bc_organ](patches/bc_organ.scd) | Additive organ of four pulsing voices with rotor |
| [bc_pad](patches/bc_pad.scd) | Slow chord pad moving through a progression of up to 8 chords |
| [bc_pluck](patches/bc_pluck.scd) | Six Karplus-Strong strings strumming palette chords |
| [bc_shepard](patches/bc_shepard.scd) | Endless Shepard–Risset glissandi |
| [bc_wind](patches/bc_wind.scd) | Wind, waves, rain and rumble, plus a wind that sings in tune |

### Writing a patch

A patch is a `.scd` file that writes its SynthDef with `.writeDefFile(thisProcess.argv[0])`, plus an optional `<name>.map` that lays out the knobs:

```
@page MAIN
filter resonance delay feedback
amp tempo:exp:40:240 tuning:tuning width
@page VOICE
shape:SAW/PULSE/TRI  octave:-2..2  - drift:bi
b1=play b2=freeze b3=t_mutate:trig b4=fill:hold
```

- **Order.** Control names go in knob order, and `-` leaves a knob empty. `@page NAME` starts a page, and there can be any number of pages.
- **Hints** set the label after a name:

  | Hint | Shows |
  |---|---|
  | `:A/B/C` | Named choices |
  | `:1..16` | A whole number |
  | `:exp:LO:HI` | An exponential range |
  | `:bi` | A value around zero |
  | `:tuning` | The tuning name |
  | `:step` | A palette note |
  | `:slot` | A palette slot and its note |

- **Tunings.** `@tuning NAME …` lines define the tunings, as ratios or cents.
- **Buttons.** Assign buttons with `bN=control`, plus a mode: toggle (the default), `:hold` or `:trig`.
- **No map.** Without a map, the knobs follow the SynthDef's control order.

**On the device:**
1. Copy the `.scd` and `.map` into `BrickCollider/patches/`. The patch appears in PATCHES tagged NEW.
2. Press **A**. The bundled sclang compiles it in 3–6 s while the sound keeps playing, then loads it.
3. If the compile fails, the patch is tagged ERROR and the panel shows sclang's error lines.

Compiled defs go to `synthdefs/` with a `.stamp` holding a hash of their source and map. When you edit either one, the patch shows CHANGED and recompiles on its next load.

**From the Mac:**

```bash
scripts/push-synth.sh patches/my_patch.scd
```

This pushes the source and map and switches the running BrickCollider to the patch. The Brick compiles it and swaps the synth without restarting audio or the screen, keeping knob values for controls with the same name. It prints `compiled …` or sclang's errors. No SuperCollider is needed on the Mac.

## Where things are kept

Everything is plain text on the SD card, so you can edit it on a computer too.

```
BrickCollider/patches/<name>.scd, .map       patch sources (compiled on the Brick)
BrickCollider/synthdefs/<name>.scsyndef      compiled patches, with .map and .stamp
BrickCollider/programs/<patch>/NN.prog       set NN of a patch: values by name
BrickCollider/programs/<patch>/patch.txt     the patch's last used set
BrickCollider/programs/last.txt              the patch to start with
BrickCollider/programs/system.txt            SYS settings
BrickCollider/recordings/rec-NNN.wav         recordings (24-bit stereo)
```

## How it works

```
 knob controller ──USB MIDI──┐
 d-pad, buttons ──evdev──────┤
                             ▼
                  bcknobs (Rust, std only) ──/dev/fb0──▶ screen
                     │   │
          OSC (UDP)  │   └─ MIDI clock and notes ──▶ other MIDI devices
                     ▼
                  scsynth 3.11.2 ──JACK──▶ hw:0,0 (codec, no dmix)
                     ▲
          sclang 3.11.2 (headless, compiles .scd → .scsyndef on demand)
```

- **bcknobs** reads MIDI and the Brick's inputs, draws the grid straight to the framebuffer and controls scsynth over OSC. It writes only changed rectangles and spreads big redraws over several frames, because large framebuffer writes starve the audio threads.
- **`bc start`** runs `jackd` directly on `hw:0,0`. This bypasses the system's dmix and its roughly 170 ms of buffering. Then it starts `scsynth` on UDP 57110. LEVEL is applied after the patch by `bc_master`, which has a limiter so a boost doesn't clip.
- **Nothing is compiled on the Mac or on the Brick, except patches.** CI ([.github/workflows/build.yml](.github/workflows/build.yml)):
  - runs on GitHub's arm64 runners inside `debian:bullseye`, whose glibc 2.31 and GCC 10 libstdc++ are no newer than what the Brick has, so the output runs unmodified;
  - builds scsynth, jackd, a headless sclang and bcknobs;
  - compiles and stamps the bundled patches;
  - uploads an SD-card-ready `BrickCollider/` folder, plus a release zip for `v*` tags.

  [scripts/check-abi.sh](scripts/check-abi.sh) fails the build if anything needs glibc > 2.33.

### From the command line

Over adb, the on-device script `bc` controls everything:

```bash
adb shell /mnt/SDCARD/BrickCollider/bc start 256 3
```

```bash
adb shell /mnt/SDCARD/BrickCollider/bc ui
```

```bash
adb shell /mnt/SDCARD/BrickCollider/bc status
```

```bash
adb shell /mnt/SDCARD/BrickCollider/bc stop
```

- **`bc start [period] [nperiods] [rate]`** starts the audio.
- **`bc ui`** runs the screen, the same as the Tools entry.
- **`bc knobs`** runs the knobs without the screen.
- **`bc tone 440`** plays a test tone.

Logs go to `/tmp/brickcollider/`.

## Repository layout

```
knobs/                    bcknobs: MIDI and buttons -> OSC, the screens, sets, on-device compiling
patches/                  the bundled patches (.scd + .map)
device/bc                 on-device control script (busybox sh)
device/BrickCollider.pak  NextUI Tools launcher
tools/oscsend.c           minimal OSC sender (the Brick has no python)
tools/mksynthdef.py       writes binary SynthDefs without sclang
scripts/deploy.sh         Mac: download the CI build and adb push it
scripts/push-synth.sh     Mac: push a patch source; the Brick compiles and hot-swaps it
scripts/bundle-debian.sh  CI: collect scsynth, jackd, sclang, plugins and the libs the Brick lacks
scripts/check-abi.sh      CI: fail if anything needs glibc > 2.33 or GLIBCXX > 3.4.28
docs/                     hardware and audio investigation reports
```

## Add-on: PicoCalc sclang terminal

If `/mnt/SDCARD/picoterm/picoterm.sh` exists, the Tools launcher starts it in
the background once the audio runs, and stops it when BrickCollider quits. It's
a sclang REPL for a ClockworkPi PicoCalc plugged into the Brick's second USB
port, from the separate `picocalc-sclang-terminal` repo. Its synths play in
their own group ahead of `bc_master`, and its stop-all leaves the patch alone.
Without that file, nothing changes.

Its pieces (`/mnt/SDCARD/picoterm/pieces/*.txt`) are listed in PROGRAMS →
PATCHES after the patches, marked PIECE, with their text in the panel. A sends
`/picoterm/open NAME` to picoterm's sclang (UDP 57130) and the piece opens on
the PicoCalc, where its lines can be fired one by one, by paragraph or all at
once. The piece open on the calc is tagged ON CALC. L1/R1 skip pieces.
Strudel scores (`*.strudel`, marked SCORE) are listed the same way; picoterm
plays them with rustel, through scsynth's two inputs, so LEVEL, the limiter and
REC apply to them.

While a score with sliders plays (`.lpf(slider(800, 100, 4000, 10))`), they are on
a SCORE page after SYS, each with its own range and steps. The page comes up when
the score starts; from the first page, L1 goes to it. Score sliders aren't stored
in sets, and MOD can't target them.

Scores have a mixer, `bc_score`, which loads by itself when one is opened (from the
list or on the calc) and gives way to `bc_picoterm` when a piece is. The lanes play in
four groups: KICK, BASS, SYNTH and PERC (picoterm decides by their names). GROUPS has
per group a level, FILT (left low-pass, right high-pass), DRIVE and FX, the send to the
delay and reverb. FX has DUCK, how far the kick pushes each group down, the delay,
the reverb and a master filter. At the starting values the score sounds as written.
A score can also set this mixer and the MOD page itself, for each scene and over time
(`// mix` and `// move` lines, see picoterm's README); a knob you turn is yours until the
score starts again. TAPE has DELAY_DRIVE (saturation in the delay's feedback), DELAY_WOW (an
unsteady tape) and GLUE (compression and soft saturation of the whole mix).

With a score open, SELECT shows **PARTS** instead of SETS: the parts of its song, the one that
plays with the bars that are left, and in the last row scenes A to D.
- **A** goes to the selected part or scene from the next bar on, **L1 / R1** to the part before
  or after.
- **START** pressed twice keeps the mix as it is now for that scene: picoterm writes it into
  the score.
- **X** goes on to PATCHES, then to the mixer's own SETS.

Sets, morphs and MOD work as with any patch. While mini tracks play, the patch that
is loaded stays.

Opening a piece also loads `bc_picoterm`, the patch for pieces, and returns to
the knob pages. While it's loaded, picoterm's tracks play through it instead of
straight to the output, so the Brick shapes the sound while the calc changes
the patterns:

- SOUND: per instrument CUT, RES, REL and DRIVE (pad: WIDTH), drums TUNE, DECAY,
  TONE and DRIVE. Centre = as written in the piece; they act on notes already
  sounding.
- MIX: a level and an effects send per group (drums, bass, lead, pad, pluck,
  bell), master AMP and FILTER.
- FX: a delay synced to the piece's tempo, a reverb, LOW CUT.

Sets, morphs and recording work as with any patch. The bus numbers both sides
use are listed at the top of `patches/bc_picoterm.scd`.

## Notes

- **Development history.**
  - The hardware and audio investigation is in [docs/phase1-hardware.md](docs/phase1-hardware.md) and [docs/phase2-3-audio.md](docs/phase2-3-audio.md). It covers buffer sizes, load, the CPU governor and a 30-minute stability run.
  - The controller capture is in [docs/phase4](docs/phase4/README.md).
- **SD card.** It's exFAT, so the bundle has no symlinks. Libraries are copied under their soname.
- **Background processes.** One started over adb needs `start-stop-daemon -b`. `nohup` and `setsid` don't survive the adb session ending.
- **PORTS.pak.** It rewrites the first line of any file launched through it. Never launch binaries from the NextUI file browser.

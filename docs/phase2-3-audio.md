# Phase 2–3: native scsynth audio on the Brick

Date: 2026-12-06. Bundle: CI run 47701383189 (Debian 11 `supercollider-server` 3.11.2, `jackd2` 1.9.17). Raw tables are in [`phase3/`](phase3/).

## Phase 2: feasibility (done)

| Test | Result |
|---|---|
| Libraries resolve on the device | all binaries, plugins and the jack driver load: no missing libraries, no version errors |
| `jackd` on `hw:0,0` | works with `JACK_NO_AUDIO_RESERVATION=1` (without it, jackd fails trying to reach a D-Bus session bus that doesn't exist on the device); ALSA chose S24_LE at 48 kHz |
| `scsynth` with the JACK backend | "server ready", connects `out_1/2` → `system:playback_1/2`, 16 ms output latency at 256x3 |
| Real-time scheduling | jackd audio thread SCHED_FIFO 70, scsynth audio thread SCHED_FIFO 65 |
| Test tone (`bc_sine`, 440 Hz) | **audible (confirmed by ear)**; ALSA `RUNNING`, hardware pointer advancing at about 48,000 frames per second |
| Memory | jackd about 126 MB RSS, scsynth about 122 MB; about 637 MB still available |

## Phase 3: buffer sweep (done), stability run (partial)

**One sine, 60 s per setting** (`sweep-1sine-60s.txt`): 0 xruns at every setting from 512x3 down to 32x3, except 2 at 64x3. scsynth CPU rises at small periods, from 4% at 512x3 to 13% at 32x3, because the server's block size equals the JACK period.

**Load: tone + 150 quiet sines, 45 s per setting** (`sweep-150sines-45s.txt`):

| Setting | Latency | xruns | avg / peak CPU |
|---|---|---|---|
| 256x3 | 16 ms | 1 | 78 / 85 % |
| 128x2 | 5 ms | 1 | 73 / 73 % |
| 64x2 | 2.7 ms | 41 | 81 / 86 % |

**Stability run at 128x3 (8 ms), tone + 50 sines:** stopped by request after 2 minutes. 0 xruns, CPU 50%, memory flat, 33 °C, 1.8 GHz. **The 30-minute requirement has not been met yet.**

## CPU measurements at 128x3 (8 ms), sclang-compiled SynthDefs

From CI run 47703690157; raw output in `phase3/measure-128x3.txt`. Each figure is scsynth's own avg/peak CPU after 8 s.

| Load | synths | avg / peak CPU | CPU clock | cumulative xruns |
|---|---|---|---|---|
| idle | 0 | 3.7 / 3.8 % | 1416 MHz | 0 |
| **bc_perf** (Phase 4 patch), play=1, defaults | 1 | **14.0 / 14.1 %** | 1416 | 1 (when the synth was created) |
| bc_perf, all controls at maximum, feedback 0.95 | 1 | 15.1 / 15.4 % | 1416 | 1 |
| bc_perf, freeze=1 | 1 | 14.4 / 14.6 % | 1416 | 1 |
| bc_load x1 / x5 / x10 / x20 | 1–20 | 7.4 / 22.0 / 38.4 / 74.1 % | 1416→1608 | 1 |
| bc_sine x25 / x50 / x100 / x150 | 25–150 | 26.8 / 49.3 / 65.0 / 77.1 % | 1416→1800 | 1 → 7 at x100 |

Findings:
- **`bc_perf` costs about 10–11% CPU at 8 ms latency**, and its controls barely change that. That leaves plenty of headroom for the instrument as designed.
- **One xrun happened when `bc_perf` was created**, probably from allocating its 2-second delay line in the audio thread. Creating the synth once at startup avoids a dropout during performance.
- **The inconsistent per-sine cost is explained:** the `schedutil` governor raises the CPU clock as load grows (1416 → 1608 → 1800 MHz), and scsynth's CPU % is relative to whatever the clock is at that moment. At a fixed 1416 MHz, cost is roughly linear: about 1% per tiny sine synth (mostly per-synth overhead) and about 3.5% per `bc_load` voice.
- **Xruns start at about 60–65% load** (7 xruns at 100 sines).

## Open questions

- **Clock policy:** with `schedutil` the clock follows load, which makes CPU % hard to compare and may add latency spikes when it changes. Option: switch to the `performance` governor only while the instrument runs, restoring the old governor on exit (the Grampus and Dronage paks already do this). Not done yet, because it changes a system setting.
- One xrun per 45 s at 70–80% load: real headroom for an instrument is probably well below that.

## Next smallest experiments

1. Run the 30-minute stability test at 128x3 when there's time: `scripts/phase3-soak.sh 30 128 3 50`.
3. Later, once audio is stable (this decides the web live-coding editor architecture): run Debian 11 `sclang` headless on the Brick. Check that the class library compiles, and measure boot time, RSS and idle CPU. Then connect to the running scsynth (`Server.remote` on 127.0.0.1:57110), play a SynthDef, and do an `Ndef` replace with crossfade while audio keeps running. If sclang works, the editor goes browser → Rust web server → sclang. If it's too heavy, a Rust SynthDef encoder (WASM in the browser plus native on the device) sends `/d_recv` to scsynth.
2. Repeat the CPU measurement with the sclang-compiled `bc_load` and `bc_perf` (CI builds them once the workflow change is pushed). `bc_perf` is the actual Phase 4 patch, so its CPU use at 128x3 is the number that matters.

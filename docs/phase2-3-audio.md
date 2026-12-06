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

## Open questions

- **CPU cost per sine is high and inconsistent:** about 0.5% per sine with 150 sines, but about 1% per sine with 50. Possible causes: the `schedutil` governor changing clock speed, Debian's generic `-O2` build, or `Out.ar` per-synth bus mixing. To be checked with a single multi-voice SynthDef (`bc_load`) and a fixed clock.
- One xrun per 45 s at 70–80% load: real headroom for an instrument is probably well below that.

## Next smallest experiments

1. Run the 30-minute stability test at 128x3 when there's time: `scripts/phase3-soak.sh 30 128 3 50`.
2. Repeat the CPU measurement with the sclang-compiled `bc_load` and `bc_perf` (CI builds them once the workflow change is pushed). `bc_perf` is the actual Phase 4 patch, so its CPU use at 128x3 is the number that matters.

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

## Phase 3: buffer sweep and stability run (done)

**One sine, 60 s per setting** (`sweep-1sine-60s.txt`): 0 xruns at every setting from 512x3 down to 32x3, except 2 at 64x3. scsynth CPU rises at small periods, from 4% at 512x3 to 13% at 32x3, because the server's block size equals the JACK period.

**Load: tone + 150 quiet sines, 45 s per setting** (`sweep-150sines-45s.txt`):

| Setting | Latency | xruns | avg / peak CPU |
|---|---|---|---|
| 256x3 | 16 ms | 1 | 78 / 85 % |
| 128x2 | 5 ms | 1 | 73 / 73 % |
| 64x2 | 2.7 ms | 41 | 81 / 86 % |

**Stability run at 128x3 (8 ms), tone + 50 sines:** stopped by request after 2 minutes. 0 xruns, CPU 50%, memory flat, 33 °C, 1.8 GHz.

**30-minute stability run (2026-12-06, [phase3/soak-30min-bc_drift.txt](phase3/soak-30min-bc_drift.txt)): passed.** The whole instrument as played: the Tools pak (jackd on hw:0,0 at 128x3 = 8 ms, scsynth, bcknobs with the grid on screen and the knob controller attached), playing `patches/bc_drift`, governor `performance`, measured with `ATTACH=1 scripts/phase3-soak.sh 30`.

| Measure | Over 30 minutes |
|---|---|
| xruns | **0** |
| scsynth CPU | 9.9–12.5% average, peak 12.6% |
| Memory | flat: jackd 125 MB, scsynth 125 MB, bcknobs 4 MB; 645 MB available throughout |
| CPU temperature | 37–39 °C |
| Clock | 2000 MHz throughout (reported; the earlier sweep measured 1800 MHz under the same setting) |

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

## CPU governor: schedutil vs performance

Same load both times: 128x3 (8 ms), tone + 100 sines, 5 minutes each (`phase3/governor-*.txt`). `bc start ... --perf` sets every core to `performance` and `bc stop` restores the previous governor (verified: schedutil → performance → schedutil).

| Governor | xruns in 5 min | scsynth avg / peak CPU | CPU temp |
|---|---|---|---|
| schedutil (system default) | 0 | 65–66 / 66–67 % | 33–35 °C |
| **performance** (`--perf`) | 0 | **23 / 24–26 %** | 37 °C |

- **The same patch uses about a third of the CPU time with `--perf`.** Under `schedutil` the clock drops between audio callbacks (1008 MHz was sampled even under load), because the audio thread works in short bursts every 2.7 ms and the governor averages that out as low use. With `performance` it stays at 1800 MHz, this firmware's cap.
- No xruns either way in 5 minutes at this load. The real gain is about 3x more DSP headroom. The cost is about 3–4 °C more heat and higher battery drain while the instrument runs.
- **Recommendation:** use `--perf` whenever the instrument is playing; it's a candidate default for the Phase 4 launcher.
- The 30-minute stability run at 128x3 with `--perf` passed with 0 xruns (see above).
- `bc start ... --net` binds scsynth to `0.0.0.0:57110` (checked with `netstat`; the Brick was at 192.168.1.169 on WiFi). Sending OSC from the Mac over WiFi hasn't been tested yet.

## Open questions

- **Clock policy:** resolved, see the section above. `--perf` gives about 3x the headroom.
- One xrun per 45 s at 70–80% load: real headroom for an instrument is probably well below that.

## Phase 4 design (agreed, not started)

- **Input:** a USB MIDI controller with 16 absolute knobs ("OpenDeck | pico_pe", USB 1209:8472). The stock kernel sees it as ALSA card 1, `/dev/snd/midiC1D0`, sequencer client 20. The Brick's buttons do PLAY, FREEZE and PAGE, and the D-pad selects a cell for fine edits. There is no touchscreen.
- **Screen:** a 4x4 grid mirroring the knobs, each cell showing the parameter name, value and an arc. PAGE switches between banks of 16.
- **Flow:** the Rust UI reads MIDI CC and sends `/n_set` to scsynth. All parameter state stays in scsynth.
- **Pickup (soft takeover):** after a page or patch change, a knob only takes control once it crosses the current value; until then its arc is shown dim.
- **Parameter map:** names and defaults come from the loaded `.scsyndef`. An optional sidecar file (e.g. `bc_perf.map.toml`) sets which knob controls which parameter, plus range and curve. The default is the first 16 controls, 0..1 linear.
- **14-bit knobs:** each knob sends a high-precision CC pair, MSB on CC n (0–31) and LSB on CC n+32, giving value = MSB×128 + LSB (0–16383). The UI pairs them (holds the MSB briefly waiting for its LSB, and reuses the last LSB if none arrives), applies a small deadband against low-bit jitter, sends `/n_set` only on real change at no more than about 100 messages/s per knob, and compares pickup on the 14-bit value with a tolerance. During the capture, check the order (MSB first?), whether an unchanged LSB is skipped, and whether it's NRPN instead (raw bytes `B0 63/62/06/26`).
- **Practical issue:** the Brick has one USB-C port, so plugging in the controller drops adb over USB. Plan: switch to adb over WiFi first (`adb tcpip 5555`, then `adb connect <wlan0 ip>:5555`). The CC number for each knob is still unknown; capture it with `cat /dev/snd/midiC1D0` while turning knobs 1–16 in order.

## Next smallest experiments

1. **Done:** the 30-minute stability test passed with 0 xruns on the full instrument (bc_drift, 128x3, `--perf`).
3. Later, once audio is stable: a **Rust MCP server on the Mac** (stdio transport) that talks OSC over WiFi straight to scsynth on the Brick (UDP 57110). There's no web editor and no sclang on the device. SynthDefs are built from a JSON graph by a Rust `.scsyndef` encoder and sent with `/d_recv`. The tools are just OSC (`/status`, `/g_queryTree`, `/n_set`, `/d_recv`, `/s_new` with replace, `/n_free`, crossfade), with guards for amplitude cap, node count and CPU. The device side only needs `bc start ... --net`, which binds scsynth to `0.0.0.0`. That opens unauthenticated OSC to the whole WiFi network, including commands that read and write files, so it's opt-in only, for trusted networks. (Supersedes the earlier "sclang on the Brick" experiment.) The same Mac-side server also listens for `/dirt/play` from Strudel (`@strudel/osc`) or rustel and translates it into timetagged scsynth bundles with about 0.25 s of lead; there's no SuperDirt on the Brick. Timetags are run against the Brick's system clock, so the Mac/Brick clock offset (both use NTP; the Brick runs `ntpd`) has to be measured first. Running rustel natively on the Brick is a future experiment only.
2. Repeat the CPU measurement with the sclang-compiled `bc_load` and `bc_perf` (CI builds them once the workflow change is pushed). `bc_perf` is the actual Phase 4 patch, so its CPU use at 128x3 is the number that matters.

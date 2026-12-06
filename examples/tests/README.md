# Audio tests for scsynth on the Brick

`synthdefs.scd` is original code, core UGens only. It's compiled to `.scsyndef` off-device; the Brick runs **scsynth only** and is driven over OSC (UDP 57110).

| SynthDef | Phase | Purpose |
|---|---|---|
| `bc_sine` | 3 | continuous test tone (step 3); the 30-minute stability run |
| `bc_lr` | 3 | left/right channel check |
| `bc_load` | 3 | CPU scaling: add voices until `/status` CPU or xruns climb, at each buffer size |
| `bc_fbdelay` | 3 | feedback-loop stability (LocalIn/LocalOut, DelayC) |
| `bc_perf` | 4 | performance patch: `filter resonance delay feedback` (0..1), `play`, `freeze` |

## OSC cheat sheet (sent by the Rust UI or any OSC tool)

```
/d_loadDir "<dir with .scsyndef>"
/s_new "bc_sine" 1000 0 0 "freq" 440 "amp" 0.1
/n_set 1000 "freq" 220
/n_free 1000
/status                     -> /status.reply: ugens, synths, avg CPU %, peak CPU %, sample rate
/s_new "bc_perf" 2000 0 0
/n_set 2000 "play" 1 "filter" 0.7 "resonance" 0.5 "delay" 0.4 "feedback" 0.6
/n_set 2000 "freeze" 1
```


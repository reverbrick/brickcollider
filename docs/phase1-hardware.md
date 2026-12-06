# TrimUI Brick: SuperCollider instrument, Phase 1 (hardware investigation)

Date: 2026-12-06. Method: `adb shell`, read-only. Raw command output is in [`phase1/`](phase1/).
The only side effects: one second of silence played through `hw:0,0` (to dump hardware parameters) and two short-lived `sleep` test processes, both removed.

## Verified facts

| Area | Result | Source |
|---|---|---|
| SoC | Allwinner A133 (`sun50iw10p1`), 4x Cortex-A53 (part `0xd03`), aarch64 | `/proc/cpuinfo`, device-tree |
| CPU features | `fp asimd aes pmull sha1 sha2 crc32`: NEON yes; no LSE atomics, no fp16 | `/proc/cpuinfo` |
| CPU clock | 408 MHz to 2.0 GHz, governor `schedutil` (1.416 GHz at idle); all cores share one clock policy | cpufreq sysfs |
| Board | serial `TG3040…` (TrimUI Brick), temps about 32 °C at idle | cpuinfo, thermal zones |
| OS | Tina Linux (OpenWrt-based), "Neptune", target `a133-aw3`, build 2025-11-26, TrimUI firmware 1.1.1 | `/etc/os-release`, `/usr/trimui/version` |
| Kernel | 4.9.191, `CONFIG_PREEMPT=y`, `HZ=250`, high-res timers, `SND_HRTIMER`, `SND_USB_AUDIO=y`; no RT group scheduling | `/proc/config.gz` |
| Init | procd; `S99runtrimui` boots the SD card's NextUI (`.tmp_update/updater`) | `/etc/rc.d`, `ps` |
| libc | glibc 2.33, libstdc++ 6.0.28 (GCC 10) | `/lib/libc.so.6`, `/usr/lib` |
| RAM | 998 MB total, about 790 MB available with NextUI running, no swap | `/proc/meminfo` |
| Storage | rootfs is a squashfs `/rom` with an overlay (1.9 GB, writable; `/` is the overlay); `/mnt/UDISK` 4.4 GB free; SD card (exFAT) 48 GB free; `/tmp` tmpfs 487 MB | `df`, `mount` |
| Audio card | one card, `audiocodec` (`SUNXI-CODEC sun50iw10codec-0`), `hw:0,0` playback and capture | `/proc/asound/*` |
| hw:0,0 capabilities | S16_LE and S24_LE; 1–2 channels; period 32–131072 frames; 1–8 periods; mmap and rw interleaved | `aplay --dump-hw-params` |
| System default PCM | `asym` → `plug` → `softvol` → **dmix** at `hw:audiocodec,0`, S16_LE, **48 kHz, period 2048, buffer 8192** (about 42.7 ms period, 170 ms buffer) | `/etc/asound.conf` |
| Mixer | `DAC volume` 160/255, `digital volume` 6/63, `HpSpeaker` on, `LINEOUT` off | `amixer scontents` |
| Audio sharing | no PulseAudio, JACK or PipeWire; nothing held the PCM when checked | `ps`, `fuser` |
| ALSA user tools | `aplay`, `arecord`, `amixer`, `alsactl`; no `speaker-test` | `which` |
| Native ARM64 | yes: decks4all (SDL2/GLES), Grampus and others run; we are root (`uid=0`) | earlier session, `id` |
| Real-time scheduling | root; `sched_rt_runtime_us=950000` (the default 95% cap); `chrt` and `taskset` are not installed (the program must set its own priority, as Dronage does) | `/proc/sys`, `which` |
| Background processes | `nohup … &` and `setsid` do **not** survive the adb shell exiting; `start-stop-daemon -S -b` **does** | test |
| Libraries present | libasound, libsndfile 1.0.28, fftw3 (double precision only, in `/usr/trimui/lib`), libudev, libreadline 6, libncurses 5, avahi, dbus, libz, SDL2 2.30.8 (`/usr/trimui/lib`) | `ls` |
| Libraries absent | JACK, PortAudio, libsamplerate, fftw3f | `ls` |
| Dev tools | none on the device: no gcc, make, cmake, python3, git, strace, ldd, chrt; `opkg` exists (288 packages) but is not used | `which` |
| On the Mac | `zig` (cross C/C++ compiler for aarch64-linux-gnu.2.33) | earlier session |

## Assumptions (not yet verified)

- The codec's real rate list is probably 8–192 kHz. The driver reports `(0, 4294967295]`, so the rates that actually work need testing.
- Earlier logs from the Grampus and Dronage launchers suggest the system mixer runs well at 48 kHz.
- `/sys/power/state` offers `freeze mem`; NextUI's keymon presumably suspends on the power button. Behaviour while audio is running is untested.
- The A53's single shared clock and its low first thermal trip (58 °C, from Dronage's launcher notes) will cap sustained DSP load.

## What this means for SuperCollider

- **Works in our favour:** 64-bit ARM with NEON, a PREEMPT kernel, root access for real-time priority, direct `hw:0,0` access with small periods, and enough RAM.
- **Constraints:** glibc 2.33 means binaries must be built against glibc 2.33 or older. There's no JACK on the device, and scsynth's Linux audio backends are JACK or PortAudio. The system dmix has about 170 ms of buffering, so low latency requires opening `hw:0,0` directly, which means NextUI's sounds can't play at the same time; that's acceptable for a dedicated instrument.
- **Background running:** use `start-stop-daemon -b`, or let the UI launcher own the process.

## Next smallest useful experiment (Phase 2)

Get an `scsynth` that runs on glibc 2.33 with no system changes, kept in one folder on the SD card:

- **A. Debian 11 "bullseye" arm64 packages** (SuperCollider 3.11.2, glibc 2.31, GCC 10 runtime, matching the device). Extract `supercollider-server` and `jackd2` plus their few dependencies into `/mnt/SDCARD/sc/`. Run `jackd -d alsa -d hw:0,0 -r 48000 -p 128 -n 3`, then `scsynth -u 57110`. No compiling; tests feasibility fastest.
- **B. Cross-compile scsynth from source with `zig c++`** for `aarch64-linux-gnu.2.33`, using PortAudio's ALSA backend (no JACK) and static dependencies. A cleaner end result, but more build work.

Recommendation: A first, to prove audio and measure latency and CPU; then B only if JACK turns out to be a problem.

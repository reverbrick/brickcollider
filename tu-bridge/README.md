# BrickBridge: the Temps Utile as BrickCollider's modular interface

A firmware for the [Temps Utile](https://github.com/mxmxmx/temps_utile-) (mxmxmx's 14HP Teensy 3.2 clock module) that adds a **BrickBridge** app next to the stock **6xclocks** app. Connected to the Brick over USB, the module turns BrickCollider's MIDI out into gates, triggers, a clock and a microtonal 1V/oct CV. It also clocks BrickCollider from the modular.

> **Status: builds and passes its PC tests. It hasn't run on a Temps Utile yet.**

## What goes where

| Temps Utile | BrickBridge | Comes from / goes to |
|---|---|---|
| Out 1, 2, 3 | Gates, high while a note is held. They go low for 1 ms on each new note, so envelopes retrigger. | BrickCollider tracks 1–3 (MIDI ch 1–3) |
| **Out 4** | **1V/oct pitch, pitch bend included.** C4 = 0 V. It uses your module's DAC calibration, about 3 cents per step. | One track's notes (**CV track**) |
| Out 5 | **drums**: a trigger per note on track 4. **reset**: a trigger on the first clock after Start or a pause. **run**: high while the clock runs. | Track 4 (MIDI ch 10) / MIDI clock |
| Out 6 | Clock, divided (**Clock out**) | MIDI clock from the Brick |
| TR1 | MIDI clock to the Brick: 6 clocks per pulse at 1/16, spread over the pulse interval | BrickCollider SYS clock **EXT** |
| TR2 | **auto**: TR1 starting sends Start, 1 s without TR1 sends Stop, a TR2 trigger restarts from the downbeat. **toggle**: each trigger starts or stops. **gate**: running while high. | Start / Stop |
| CV 1–4 | Not used yet | |

On the Brick, set SYS **notes out** and **clock out** on, with clock **INT**, to drive the modular. Set clock **EXT** to follow TR1. BrickCollider sends microtonal pitches as note plus pitch bend (±2 semitones), so leave **Bend range** at 2.

## Controls

| | |
|---|---|
| Right encoder | Choose a setting. Turn it while editing to change the value. |
| Right button | Start or stop editing the selected setting |
| Left encoder | Change the selected setting directly |
| Up | Start or stop the Brick by hand (sends Start or Stop) |
| Down | All gates off (panic) |
| Long press right | Temps Utile app menu: switch between BrickBridge and 6xclocks, save settings to a slot, load them back |

The screen shows the tempo and its source (USB or TR1), RUN or STOP, which outputs are high, and the CV note with its cents.

| Setting | Values | Default |
|---|---|---|
| CV track | 1, 2, 3 | 1 |
| CV octave | −3 … +3 | 0 |
| Bend range | 1 … 12 semitones | 2 |
| Out 5 | drums, reset, run | drums |
| Clock out | 1/4, 1/8, 1/16, 1/32, 24ppq | 1/16 |
| TR1 in | 1/4, 1/8, 1/16, 24ppq (what one TR1 pulse is) | 1/16 |
| TR2 in | auto, toggle, gate | auto |
| Trig len | 1 … 50 ms | 10 ms |

Settings are kept the way the stock firmware keeps them: save them to a slot from the app menu, and the last used slot loads at power-up.

## Connecting it

1. **Check the Teensy's VIN–VUSB trace before connecting the Brick while the rack is powered.** On the underside of the Teensy 3.2 there's a small pad between VIN and VUSB. If it isn't cut, the rack's 5 V goes out of the USB socket into the Brick. Many builds cut it; check yours. If it's intact, cut it, or use a USB cable or adapter that doesn't carry power.
2. The Brick has one USB-C port, and the knob controller uses it. Connect both through a **USB hub**. A hub hasn't been tested with the Brick yet.
3. The Teensy's micro-USB socket faces the back of the case. Run a cable from it to the front.

The module shows up as the ALSA card `BrickBridge`. BrickCollider sends it clock and notes and reads clock from it. It's never taken as the knob controller, even when it's the only device connected.

## Flashing

On the Mac, with `teensy_loader_cli` installed (`brew install teensy_loader_cli`) and the Teensy connected:

```bash
scripts/flash-tu.sh                 # latest CI build
scripts/flash-tu.sh stock.hex       # any other hex, e.g. the stock firmware, to go back
```

A Teensy can't be bricked by a bad firmware: its bootloader is a separate chip. Calibration is read and never written, so it's the same in both firmwares. Saved slots of the stock 6xclocks app are kept.

## Building

```bash
pio run -d tu-bridge     # .pio/build/teensy31/firmware.hex
g++ -std=c++11 -I tu-bridge/firmware tu-bridge/test/test_logic.cpp -o test_logic && ./test_logic
```

CI does both (job `tu-bridge`, artifact `brickbridge-tu`).

## Source

`firmware/` is the Temps Utile v1.3 firmware (`soft/t_u_REV` of mxmxmx/temps_utile- at `87b4f75`, MIT, by Max Stadler and Patrick Dowling), with these changes:

- `APP_BRIDGE.cpp`, `APP_BRIDGE.h`: the bridge app. `bridge_logic.h`: its hardware-free parts, tested in `test/`.
- `TU_apps.cpp`: BrickBridge is registered as the first (default) app.
- `usb_names.c`: USB product name `BrickBridge`. `platformio.ini`: USB type MIDI + Serial.
- So it builds with PlatformIO `teensy@4.12.0` (gcc 5.4): `TU_outputs.cpp` includes `<Arduino.h>` instead of the removed `<spififo.h>`.

The Temps Utile hardware is CC BY-NC-SA 4.0. This folder only contains firmware.

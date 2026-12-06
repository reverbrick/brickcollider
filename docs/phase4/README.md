# Phase 4: MIDI controller capture

Controller: "OpenDeck | pico_pe" (Shantea Controls), USB full speed, ALSA card 1 `picope`, raw MIDI `/dev/snd/midiC1D0`.
Captured with `device/midicap`, which records in the background with no live adb. The cable swap takes the Brick's only USB port, and `adb tcpip` stops adbd on this firmware, so there's no adb over WiFi.
Raw bytes: `midi-capture.bin` (7332 bytes). Decoded: `cc-map.txt`.

## Verified

- **Plain 14-bit CC on MIDI channel 1** (`B0`). No NRPN and no running status: every message carries its status byte.
- **The 16 knobs are CC 0–15 (MSB), with CC 32–47 as LSB.** On connect the controller sends a snapshot of all 16 knob values (MSB+LSB pairs, in the order 3 11 7 15 1 9 5 13 2 10 6 14 0 8 4 12).
- **MSB always comes first, immediately followed by its LSB.** During a turn the MSB is resent even when unchanged (e.g. `B0 0F 4C`, `B0 2F 65`, `B0 0F 4C`, `B0 2F 23`…), so each pair is a complete 14-bit value: `value = MSB*128 + LSB`, range 0..16383.
- About 1200 pairs for one back-and-forth turn: roughly 10 messages per 1% of travel, so rate-limiting `/n_set` is necessary.
- Right after the snapshot came 4 **MSB-only** messages with value 0 for CC 3, 2, 1, 0 (no LSB). Cause unknown; the UI should treat an MSB with no LSB following as "reuse the last LSB".

## Knob layout (second capture, `midi-capture-2.bin`, `cc-map-2.txt`)

Twelve knobs turned in order sent **CC 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0**: the CC number counts down. The first bcknobs test showed that the capture started at the second row: the knob mapped to CC 11 was physical knob 5. Corrected map, knob 1..16 → CC: `15 14 13 12 11 10 9 8 7 6 5 4 3 2 1 0` (knob n = CC 16−n). Every knob reached full or near-full travel, from about 0 to 10k–16k.

Also verified: **the controller and adb over USB work at the same time** on this setup, so no cable swaps are needed.

## Buttons (third capture)

The 4 buttons send **CC 0–3 on channel 1, MSB only**: 127 on press and 0 on release (button n = CC n−1). These are the same CC numbers as knobs 13–16, but a knob's MSB is always followed by its LSB, and a button's never is. The "4 odd MSB-only zeros" in the first capture were the buttons' state snapshot. bcknobs treats an MSB that isn't followed by its LSB (next message, or 4 ms of silence) as a button.

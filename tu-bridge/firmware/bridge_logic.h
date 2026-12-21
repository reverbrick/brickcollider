// BrickBridge: the parts of the bridge with no hardware in them, so they can be
// tested on a PC (tu-bridge/test). No Arduino headers here.
#ifndef BRIDGE_LOGIC_H_
#define BRIDGE_LOGIC_H_

#include <stdint.h>

namespace bridge {

// Notes held on one MIDI channel, most recent last (last-note priority).
struct NoteStack {
  static constexpr int kSize = 8;
  uint8_t notes[kSize];
  uint8_t count = 0;

  void clear() { count = 0; }
  bool empty() const { return count == 0; }
  uint8_t last() const { return count ? notes[count - 1] : 0; }

  void remove(uint8_t note) {
    for (int i = 0; i < count; ++i) {
      if (notes[i] == note) {
        for (int j = i; j < count - 1; ++j) notes[j] = notes[j + 1];
        --count;
        return;
      }
    }
  }

  void push(uint8_t note) {
    remove(note);
    if (count == kSize) remove(notes[0]);  // full: drop the oldest
    notes[count++] = note;
  }
};

// 14-bit pitch bend (0..16383, centre 8192) to semitones for a +-range bend.
inline float bend_semitones(uint16_t bend, int range) {
  return (static_cast<float>(bend) - 8192.0f) / 8192.0f * static_cast<float>(range);
}

// 1V/oct: MIDI note 60 (C4) is 0 V, shifted by whole octaves.
inline float note_volts(float note, int octave) {
  return (note - 60.0f) / 12.0f + static_cast<float>(octave);
}

// DAC code for a voltage, piecewise linear through the Temps Utile's five
// calibration points, which are the codes for -4, -2, 0, +2 and +4 V.
// Outside that range the nearest segment is extended; the result is
// clamped to the 12-bit DAC.
inline uint16_t volts_to_code(float volts, const uint16_t points[5]) {
  int seg = static_cast<int>((volts + 4.0f) / 2.0f + 8.0f) - 8;  // floor
  if (seg < 0) seg = 0;
  if (seg > 3) seg = 3;
  const float v0 = -4.0f + 2.0f * static_cast<float>(seg);
  const float c0 = points[seg];
  const float c1 = points[seg + 1];
  const float code = c0 + (volts - v0) * (c1 - c0) * 0.5f + 0.5f;
  if (code <= 0.0f) return 0;
  if (code >= 4095.0f) return 4095;
  return static_cast<uint16_t>(code);
}

// Note name and cents for the display: "C#4", -50..+49 cents.
inline void note_name(float note, char out[5], int *cents) {
  static const char *const kNames[12] = {
    "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"
  };
  int whole = static_cast<int>(note + 0.5f + 128.0f) - 128;  // round
  *cents = static_cast<int>((note - static_cast<float>(whole)) * 100.0f
                            + (note >= static_cast<float>(whole) ? 0.5f : -0.5f));
  if (whole < 0) whole = 0;
  if (whole > 127) whole = 127;
  const char *n = kNames[whole % 12];
  int octave = whole / 12 - 1;
  int i = 0;
  while (*n) out[i++] = *n++;
  if (octave < 0) { out[i++] = '-'; octave = -octave; }
  out[i++] = static_cast<char>('0' + octave % 10);
  out[i] = 0;
}

// One pulse every `div` MIDI clocks (24 per quarter note). The first clock
// after reset() pulses, so the division lines up with the start of the bar.
struct ClockDivider {
  uint32_t count = 0;
  void reset() { count = 0; }
  bool clock(uint32_t div) {
    bool pulse = div == 0 || count % div == 0;
    ++count;
    return pulse;
  }
};

// MIDI clocks to send for one pulse at TR1, and when. The first goes out on
// the pulse, the rest are spread over the measured pulse interval, like
// BrickCollider's own clock out (98% of the interval, so a late pulse never
// leaves clocks pending).
struct ClockSpreader {
  uint32_t pending = 0;   // clocks still to send for the current pulse
  uint32_t next_us = 0;   // when the next one is due
  uint32_t gap_us = 0;

  // A pulse arrived. Returns the number of clocks to send now: the first of
  // this pulse plus any left over from the previous one, so the total count
  // stays exact even if the tempo jumps.
  uint32_t pulse(uint32_t now_us, uint32_t interval_us, uint32_t per_pulse) {
    uint32_t now = pending + 1;
    pending = per_pulse > 0 ? per_pulse - 1 : 0;
    gap_us = per_pulse > 0 ? static_cast<uint32_t>(static_cast<uint64_t>(interval_us) * 98 / 100 / per_pulse) : 0;
    next_us = now_us + gap_us;
    return now;
  }

  // Clocks due at `now_us` (0 or 1 per call).
  uint32_t poll(uint32_t now_us) {
    if (!pending || static_cast<int32_t>(now_us - next_us) < 0) return 0;
    --pending;
    next_us += gap_us;
    return 1;
  }

  void cancel() { pending = 0; }
};

}  // namespace bridge

#endif  // BRIDGE_LOGIC_H_

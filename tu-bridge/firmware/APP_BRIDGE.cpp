// BrickBridge: USB MIDI bridge between BrickCollider (TrimUI Brick) and the
// modular, as a Temps Utile app next to the stock 6xclocks app.
//
// From the Brick (USB MIDI in):
//   tracks 1-3 (MIDI ch 1-3)  -> gates on outputs 1-3 (retriggered on each note)
//   track 4    (MIDI ch 10)   -> triggers on output 5 (or reset / run, see Out 5)
//   one track's notes + bend  -> 1V/oct on output 4 (the DAC), C4 = 0 V
//   MIDI clock                -> divided clock on output 6
// To the Brick (USB MIDI out):
//   TR1 pulses -> MIDI clock (6 per 16th by default), for BrickCollider's EXT clock
//   TR2        -> start / stop
//
// Up: start/stop by hand. Down: all gates off. Right encoder: pick a setting,
// right button: edit it. Left encoder: change the selected setting directly.
// Long press right: the Temps Utile app menu (switch apps, save settings to a slot).

#include <Arduino.h>
#include "APP_BRIDGE.h"
#include "bridge_logic.h"
#include "TU_outputs.h"
#include "TU_digital_inputs.h"
#include "TU_calibration.h"
#include "TU_ui.h"
#include "src/display.h"
#include "usb_dev.h"

namespace {

// ---- settings ---------------------------------------------------------------

enum BridgeSetting {
  BS_CV_TRACK,
  BS_CV_OCTAVE,
  BS_BEND_RANGE,
  BS_OUT5,
  BS_CLOCK_OUT,
  BS_TR1_IN,
  BS_TR2_IN,
  BS_TRIG_MS,
  BS_LAST
};

enum Out5Mode { OUT5_DRUMS, OUT5_RESET, OUT5_RUN };
enum Tr2Mode { TR2_AUTO, TR2_TOGGLE, TR2_GATE };

const char *const kTrackLabels[] = { "1", "2", "3" };
const char *const kOut5Labels[] = { "drums", "reset", "run" };
const char *const kClockOutLabels[] = { "1/4", "1/8", "1/16", "1/32", "24ppq" };
const uint8_t kClockOutDivs[] = { 24, 12, 6, 3, 1 };
const char *const kTr1Labels[] = { "1/4", "1/8", "1/16", "24ppq" };
const uint8_t kTr1Clocks[] = { 24, 12, 6, 1 };
const char *const kTr2Labels[] = { "auto", "toggle", "gate" };

struct SettingDesc {
  const char *name;
  int8_t min, max, def;
  const char *const *labels;  // nullptr: show the number
  const char *unit;
};

const SettingDesc kSettings[BS_LAST] = {
  { "CV track",   0,  2,  0, kTrackLabels,   "" },
  { "CV octave", -3,  3,  0, nullptr,        "" },
  { "Bend range", 1, 12,  2, nullptr,        "st" },
  { "Out 5",      0,  2,  OUT5_DRUMS, kOut5Labels, "" },
  { "Clock out",  0,  4,  2, kClockOutLabels, "" },
  { "TR1 in",     0,  3,  2, kTr1Labels,     "" },
  { "TR2 in",     0,  2,  TR2_AUTO, kTr2Labels, "" },
  { "Trig len",   1, 50, 10, nullptr,        "ms" },
};

int8_t bb_settings[BS_LAST];

int setting(BridgeSetting s) { return bb_settings[s]; }

// ---- timing -----------------------------------------------------------------

constexpr uint32_t kIsrHz = TU_CORE_ISR_FREQ;
constexpr uint32_t ms_to_ticks(uint32_t ms) { return ms * kIsrHz / 1000; }
constexpr uint32_t kRetrigTicks = ms_to_ticks(1);        // gate low between notes
constexpr uint32_t kClockSilenceUs = 300000;             // MIDI clock stopped
constexpr uint32_t kTr1SilenceUs = 1000000;              // TR1 stopped (auto stop)
constexpr uint32_t kTr1MaxIntervalUs = 2000000;

// ---- state shared with the ISR ---------------------------------------------

volatile bool gate_held[3];
volatile uint32_t retrig_ticks[3];
volatile uint32_t pulse5_ticks;
volatile uint32_t pulse6_ticks;
volatile bool run_state;
volatile uint16_t dac_code;
volatile uint32_t tr1_count;
volatile uint32_t tr2_count;

// ---- main-loop state ---------------------------------------------------------

bridge::NoteStack stacks[3];
uint16_t bends[3] = { 8192, 8192, 8192 };
float cv_note = 60.0f;
bool cv_has_note = false;

bridge::ClockDivider divider;
bool clock_seen = false;
uint32_t last_clock_us = 0;
float clock_interval_us = 0.0f;   // smoothed MIDI clock interval
bool reset_pending = false;       // next clock is a downbeat

bridge::ClockSpreader spreader;
uint32_t tr1_seen = 0, tr2_seen = 0;
bool tr1_have_last = false;
uint32_t tr1_last_us = 0;
uint32_t tr1_interval_us = 0;
bool ext_running = false;         // what we told the Brick (start/stop)
bool tr2_level = false;
bool sent = false;                // MIDI waiting for send_now()

enum ClockSource { SRC_NONE, SRC_MIDI, SRC_TR1 };
ClockSource clock_source = SRC_NONE;

int cursor = 0;
bool editing = false;

uint32_t trig_ticks() { return ms_to_ticks(setting(BS_TRIG_MS)); }

// ---- outputs ----------------------------------------------------------------

// CV from the held note of the CV track; with no note held, the last note stays
// (shifted if the octave changes).
void update_cv() {
  const int t = setting(BS_CV_TRACK);
  if (!stacks[t].empty()) {
    cv_note = stacks[t].last() + bridge::bend_semitones(bends[t], setting(BS_BEND_RANGE));
    cv_has_note = true;
  }
  if (!cv_has_note) return;
  const float volts = bridge::note_volts(cv_note, setting(BS_CV_OCTAVE));
  dac_code = bridge::volts_to_code(volts, TU::calibration_data.dac.calibration_points[0]);
}

void all_off() {
  for (int i = 0; i < 3; ++i) {
    stacks[i].clear();
    gate_held[i] = false;
    retrig_ticks[i] = 0;
  }
  pulse5_ticks = pulse6_ticks = 0;
}

// ---- MIDI to the Brick -------------------------------------------------------

void send_realtime(uint8_t type) {
  usbMIDI.sendRealTime(type);
  sent = true;
}

void send_start() {
  spreader.cancel();
  send_realtime(usbMIDI.Start);
  ext_running = true;
}

void send_stop() {
  spreader.cancel();
  send_realtime(usbMIDI.Stop);
  ext_running = false;
}

// ---- MIDI from the Brick -----------------------------------------------------

void note_on(int ch, uint8_t note) {
  if (ch < 3) {
    if (gate_held[ch]) retrig_ticks[ch] = kRetrigTicks;
    stacks[ch].push(note);
    gate_held[ch] = true;
    if (ch == setting(BS_CV_TRACK)) update_cv();
  } else if (ch == 9 && setting(BS_OUT5) == OUT5_DRUMS) {
    pulse5_ticks = trig_ticks();
  }
}

void note_off(int ch, uint8_t note) {
  if (ch >= 3) return;
  stacks[ch].remove(note);
  gate_held[ch] = !stacks[ch].empty();
  if (ch == setting(BS_CV_TRACK) && !stacks[ch].empty()) update_cv();
}

void midi_clock(uint32_t now) {
  if (clock_seen && now - last_clock_us < kClockSilenceUs) {
    const float iv = static_cast<float>(now - last_clock_us);
    clock_interval_us = clock_interval_us > 0.0f ? clock_interval_us * 0.9f + iv * 0.1f : iv;
  } else {
    // first clock after a pause: BrickCollider sends no Start when it stops
    // and starts again, so treat it as the downbeat
    divider.reset();
    reset_pending = true;
    clock_interval_us = 0.0f;
  }
  clock_seen = true;
  last_clock_us = now;
  clock_source = SRC_MIDI;
  run_state = true;

  if (reset_pending && setting(BS_OUT5) == OUT5_RESET) pulse5_ticks = trig_ticks();
  reset_pending = false;
  if (divider.clock(kClockOutDivs[setting(BS_CLOCK_OUT)])) pulse6_ticks = trig_ticks();
}

void read_midi(uint32_t now) {
  while (usbMIDI.read()) {
    const uint8_t type = usbMIDI.getType();
    const int ch = usbMIDI.getChannel() - 1;
    switch (type) {
      case usbMIDI.NoteOn: note_on(ch, usbMIDI.getData1()); break;
      case usbMIDI.NoteOff: note_off(ch, usbMIDI.getData1()); break;
      case usbMIDI.PitchBend:
        if (ch < 3) {
          bends[ch] = usbMIDI.getData1() | (usbMIDI.getData2() << 7);
          if (ch == setting(BS_CV_TRACK)) update_cv();
        }
        break;
      case usbMIDI.Clock: midi_clock(now); break;
      case usbMIDI.Start:
        divider.reset();
        reset_pending = true;
        run_state = true;
        break;
      case usbMIDI.Continue: run_state = true; break;
      case usbMIDI.Stop: run_state = false; break;
      default: break;
    }
  }
}

// ---- TR1 / TR2 to the Brick --------------------------------------------------

void tr1_pulse(uint32_t now) {
  const uint32_t per_pulse = kTr1Clocks[setting(BS_TR1_IN)];
  uint32_t interval;
  if (tr1_have_last && now - tr1_last_us < kTr1MaxIntervalUs) {
    interval = now - tr1_last_us;
  } else {
    // first pulse: assume 120 BPM until the second one
    interval = 500000 * per_pulse / 24;
  }
  tr1_interval_us = interval;
  tr1_have_last = true;
  tr1_last_us = now;
  clock_source = SRC_TR1;

  if (setting(BS_TR2_IN) == TR2_AUTO && !ext_running) send_start();
  for (uint32_t n = spreader.pulse(now, interval, per_pulse); n; --n)
    send_realtime(usbMIDI.Clock);
}

void tr2_trigger() {
  switch (setting(BS_TR2_IN)) {
    case TR2_AUTO: send_start(); break;   // reset: start again from the downbeat
    case TR2_TOGGLE: if (ext_running) send_stop(); else send_start(); break;
    default: break;
  }
}

void poll_inputs(uint32_t now) {
  const uint32_t c1 = tr1_count;
  while (tr1_seen != c1) { ++tr1_seen; tr1_pulse(now); }
  const uint32_t c2 = tr2_count;
  while (tr2_seen != c2) { ++tr2_seen; tr2_trigger(); }

  while (spreader.poll(now)) send_realtime(usbMIDI.Clock);

  if (setting(BS_TR2_IN) == TR2_GATE) {
    const bool level = TU::DigitalInputs::read_immediate(TU::DIGITAL_INPUT_2);
    if (level != tr2_level) {
      tr2_level = level;
      if (level) send_start(); else send_stop();
    }
  }

  if (tr1_have_last && now - tr1_last_us > kTr1SilenceUs) {
    tr1_have_last = false;
    if (setting(BS_TR2_IN) == TR2_AUTO && ext_running) send_stop();
  }

  if (clock_seen && now - last_clock_us > kClockSilenceUs) {
    clock_seen = false;
    run_state = false;
  }
}

// ---- display -----------------------------------------------------------------

float bpm() {
  if (clock_source == SRC_MIDI && clock_seen && clock_interval_us > 0.0f)
    return 60.0e6f / (clock_interval_us * 24.0f);
  if (clock_source == SRC_TR1 && tr1_have_last && tr1_interval_us)
    return 60.0e6f * kTr1Clocks[setting(BS_TR1_IN)] / (tr1_interval_us * 24.0f);
  return 0.0f;
}

void print_value(int s) {
  const SettingDesc &d = kSettings[s];
  if (d.labels) {
    graphics.print(d.labels[bb_settings[s] - d.min]);
  } else {
    if (d.min < 0 && bb_settings[s] > 0) graphics.print('+');
    graphics.print(static_cast<int>(bb_settings[s]));
    graphics.print(d.unit);
  }
}

void draw_status() {
  // title
  graphics.setPrintPos(2, 2);
  graphics.print("BrickBridge");
  graphics.setPrintPos(128 - 6 * 6 - 2, 2);
  graphics.print(usb_configuration ? "   USB" : "no USB");
  graphics.invertRect(0, 0, 128, 11);

  // tempo and transport
  graphics.setPrintPos(2, 14);
  const float b = bpm();
  if (b > 0.0f) {
    const int tenths = static_cast<int>(b * 10.0f + 0.5f);
    graphics.print(tenths / 10);
    graphics.print('.');
    graphics.print(tenths % 10);
    graphics.print(clock_source == SRC_MIDI ? " bpm USB" : " bpm TR1");
  } else {
    graphics.print("no clock");
  }
  graphics.setPrintPos(128 - 4 * 6 - 2, 14);
  if (clock_source == SRC_TR1) graphics.print(ext_running ? " RUN" : "STOP");
  else graphics.print(run_state ? " RUN" : "STOP");

  // outputs: gates 1 2 3 5 6, then the CV note
  static const char kOut[5] = { '1', '2', '3', '5', '6' };
  for (int i = 0; i < 5; ++i) {
    bool on;
    if (i < 3) on = gate_held[i] && !retrig_ticks[i];
    else if (i == 3) on = setting(BS_OUT5) == OUT5_RUN ? run_state : pulse5_ticks > 0;
    else on = pulse6_ticks > 0;
    const weegfx::coord_t x = 2 + i * 12;
    graphics.setPrintPos(x, 26);
    graphics.print(kOut[i]);
    if (on) graphics.invertRect(x - 1, 25, 7, 10);
  }
  graphics.setPrintPos(64, 26);
  if (cv_has_note) {
    char name[5];
    int cents;
    bridge::note_name(cv_note + 12.0f * setting(BS_CV_OCTAVE), name, &cents);
    graphics.print(name);
    graphics.print(cents < 0 ? " " : " +");
    graphics.print(cents);
    graphics.print('c');
  } else {
    graphics.print("CV --");
  }
  graphics.drawHLine(0, 37, 128);
}

}  // namespace

// ---- app interface -------------------------------------------------------------

void BRIDGE_reset() {
  for (int i = 0; i < BS_LAST; ++i) bb_settings[i] = kSettings[i].def;
}

void BRIDGE_init() {
  BRIDGE_reset();
  all_off();
  dac_code = TU::calibration_data.dac.calibration_points[0][TU::OUTPUTS::kOctaveZero];
}

size_t BRIDGE_storageSize() {
  return sizeof(bb_settings);
}

size_t BRIDGE_save(util::StreamBufferWriter &stream_buffer) {
  stream_buffer.Write(bb_settings);
  return stream_buffer.overflow() ? 0 : stream_buffer.written();
}

size_t BRIDGE_restore(util::StreamBufferReader &stream_buffer) {
  stream_buffer.Read(bb_settings);
  for (int i = 0; i < BS_LAST; ++i) {
    if (bb_settings[i] < kSettings[i].min || bb_settings[i] > kSettings[i].max)
      bb_settings[i] = kSettings[i].def;
  }
  return stream_buffer.underflow() ? 0 : stream_buffer.read();
}

void BRIDGE_handleAppEvent(TU::AppEvent event) {
  switch (event) {
    case TU::APP_EVENT_RESUME:
      tr1_seen = tr1_count;
      tr2_seen = tr2_count;
      tr2_level = TU::DigitalInputs::read_immediate(TU::DIGITAL_INPUT_2);
      update_cv();
      break;
    case TU::APP_EVENT_SUSPEND:
      all_off();
      editing = false;
      break;
    default:
      break;
  }
}

void BRIDGE_loop() {
  const uint32_t now = micros();
  read_midi(now);
  poll_inputs(now);
  if (sent) {
    usbMIDI.send_now();
    sent = false;
  }
}

void BRIDGE_menu() {
  draw_status();
  // two settings, the selected one first unless it's the last
  const int first = cursor < BS_LAST - 1 ? cursor : BS_LAST - 2;
  for (int i = 0; i < 2; ++i) {
    const int s = first + i;
    const weegfx::coord_t y = 41 + i * 11;
    graphics.setPrintPos(2, y);
    graphics.print(kSettings[s].name);
    graphics.setPrintPos(76, y);
    print_value(s);
    if (s == cursor) {
      if (editing) graphics.invertRect(74, y - 1, 54, 10);
      else graphics.invertRect(0, y - 1, 128, 10);
    }
  }
}

void BRIDGE_screensaver() {
  draw_status();
}

void BRIDGE_handleButtonEvent(const UI::Event &event) {
  if (event.type != UI::EVENT_BUTTON_PRESS) return;
  switch (event.control) {
    case TU::CONTROL_BUTTON_R:
      editing = !editing;
      break;
    case TU::CONTROL_BUTTON_UP:
      if (ext_running) send_stop(); else send_start();
      usbMIDI.send_now();
      sent = false;
      break;
    case TU::CONTROL_BUTTON_DOWN:
      all_off();
      break;
    default:
      break;
  }
}

static void change_setting(int s, int delta) {
  const SettingDesc &d = kSettings[s];
  int v = bb_settings[s] + delta;
  if (v < d.min) v = d.min;
  if (v > d.max) v = d.max;
  if (v == bb_settings[s]) return;
  bb_settings[s] = v;
  if (s == BS_CV_TRACK || s == BS_CV_OCTAVE || s == BS_BEND_RANGE) update_cv();
  if (s == BS_OUT5) pulse5_ticks = 0;
}

void BRIDGE_handleEncoderEvent(const UI::Event &event) {
  if (event.control == TU::CONTROL_ENCODER_L) {
    change_setting(cursor, event.value);
  } else if (event.control == TU::CONTROL_ENCODER_R) {
    if (editing) {
      change_setting(cursor, event.value);
    } else {
      int c = cursor + event.value;
      cursor = c < 0 ? 0 : c >= BS_LAST ? BS_LAST - 1 : c;
    }
  }
}

void FASTRUN BRIDGE_isr() {
  const uint32_t triggers = TU::DigitalInputs::clocked();
  if (triggers & TU::DIGITAL_INPUT_1_MASK) tr1_count = tr1_count + 1;
  if (triggers & TU::DIGITAL_INPUT_2_MASK) tr2_count = tr2_count + 1;

  static const CLOCK_CHANNEL kGateOut[3] = { CLOCK_CHANNEL_1, CLOCK_CHANNEL_2, CLOCK_CHANNEL_3 };
  for (int i = 0; i < 3; ++i) {
    const uint32_t r = retrig_ticks[i];
    if (r) retrig_ticks[i] = r - 1;
    TU::OUTPUTS::set(kGateOut[i], gate_held[i] && !r ? 1 : 0);
  }

  TU::OUTPUTS::set(CLOCK_CHANNEL_4, dac_code);

  bool out5;
  if (setting(BS_OUT5) == OUT5_RUN) {
    out5 = run_state;
  } else {
    const uint32_t p = pulse5_ticks;
    out5 = p > 0;
    if (p) pulse5_ticks = p - 1;
  }
  TU::OUTPUTS::set(CLOCK_CHANNEL_5, out5 ? 1 : 0);

  const uint32_t p6 = pulse6_ticks;
  if (p6) pulse6_ticks = p6 - 1;
  TU::OUTPUTS::set(CLOCK_CHANNEL_6, p6 ? 1 : 0);
}

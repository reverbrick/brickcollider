// PC tests for the hardware-free parts of BrickBridge.
// Run: g++ -std=c++11 -Wall -I tu-bridge/firmware tu-bridge/test/test_logic.cpp -o /tmp/t && /tmp/t
#include <cmath>
#include <cstdio>
#include <cstring>
#include "bridge_logic.h"

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { std::printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); ++failures; } } while (0)
#define NEAR(a, b, eps) CHECK(std::fabs((a) - (b)) < (eps))

int main() {
  using namespace bridge;

  // the stock firmware's default calibration: codes for -4, -2, 0, +2, +4 V
  const uint16_t pts[5] = { 514, 1375, 2236, 3097, 3960 };
  CHECK(volts_to_code(-4.0f, pts) == 514);
  CHECK(volts_to_code(0.0f, pts) == 2236);
  CHECK(volts_to_code(4.0f, pts) == 3960);
  CHECK(volts_to_code(1.0f, pts) == 2667);    // halfway between 2236 and 3097
  CHECK(volts_to_code(-3.0f, pts) == 945);
  CHECK(volts_to_code(-5.0f, pts) == 84);     // first segment extended
  CHECK(volts_to_code(5.0f, pts) == 4095);    // clamped
  CHECK(volts_to_code(-20.0f, pts) == 0);
  // monotonic across segment edges
  for (float v = -4.5f; v < 4.2f; v += 0.01f) CHECK(volts_to_code(v + 0.01f, pts) >= volts_to_code(v, pts));

  NEAR(note_volts(60.0f, 0), 0.0f, 1e-6f);
  NEAR(note_volts(72.0f, 0), 1.0f, 1e-6f);
  NEAR(note_volts(60.0f, -2), -2.0f, 1e-6f);
  NEAR(note_volts(61.0f, 0), 1.0f / 12.0f, 1e-6f);

  // BrickCollider's bend: 8192 + semis / 2 * 8192, range +-2
  NEAR(bend_semitones(8192, 2), 0.0f, 1e-6f);
  NEAR(bend_semitones(10240, 2), 0.5f, 1e-6f);
  NEAR(bend_semitones(6144, 2), -0.5f, 1e-6f);
  NEAR(bend_semitones(0, 12), -12.0f, 1e-6f);

  char name[5];
  int cents;
  note_name(60.0f, name, &cents);  CHECK(!std::strcmp(name, "C4") && cents == 0);
  note_name(60.25f, name, &cents); CHECK(!std::strcmp(name, "C4") && cents == 25);
  note_name(60.75f, name, &cents); CHECK(!std::strcmp(name, "C#4") && cents == -25);
  note_name(69.0f, name, &cents);  CHECK(!std::strcmp(name, "A4") && cents == 0);
  note_name(0.0f, name, &cents);   CHECK(!std::strcmp(name, "C-1") && cents == 0);
  note_name(127.0f, name, &cents); CHECK(!std::strcmp(name, "G9") && cents == 0);
  note_name(59.9f, name, &cents);  CHECK(!std::strcmp(name, "C4") && cents == -10);

  NoteStack s;
  CHECK(s.empty());
  s.push(60); s.push(64); s.push(67);
  CHECK(s.last() == 67 && s.count == 3);
  s.remove(67); CHECK(s.last() == 64);
  s.push(60);   CHECK(s.last() == 60 && s.count == 2);  // re-pressed note moves to the top
  s.remove(99); CHECK(s.count == 2);
  for (int n = 0; n < 20; ++n) s.push(n);
  CHECK(s.count == NoteStack::kSize && s.last() == 19 && s.notes[0] == 12);

  ClockDivider d;
  int pulses = 0, first = -1;
  for (int i = 0; i < 24; ++i) if (d.clock(6)) { if (first < 0) first = i; ++pulses; }
  CHECK(pulses == 4 && first == 0);
  d.reset(); CHECK(d.clock(24)); CHECK(!d.clock(24));
  CHECK(d.clock(1));

  // 6 clocks per pulse, 120 ms apart
  ClockSpreader c;
  CHECK(c.pulse(0, 120000, 6) == 1);
  uint32_t sent = 1;
  for (uint32_t t = 0; t <= 120000; t += 100) sent += c.poll(t);
  CHECK(sent == 6);
  CHECK(c.poll(200000) == 0);
  // a pulse arriving early flushes what's left, so the count stays exact
  CHECK(c.pulse(240000, 120000, 6) == 1);
  sent = 1;
  for (uint32_t t = 240000; t <= 260000; t += 100) sent += c.poll(t);
  uint32_t flushed = c.pulse(260000, 20000, 6);  // tempo jumped
  sent += flushed;
  for (uint32_t t = 260000; t <= 300000; t += 100) sent += c.poll(t);
  CHECK(sent == 12);
  CHECK(c.pulse(0, 0, 1) == 1 && c.poll(0) == 0);  // 24 ppq: one clock per pulse
  // micros() wraps after ~71 minutes
  CHECK(c.pulse(0xFFFFFF00u, 120000, 6) == 1);
  CHECK(c.poll(0xFFFFFF00u + 1000) == 0);
  CHECK(c.poll(0xFFFFFF00u + 19600) == 1);

  if (failures) { std::printf("%d failure(s)\n", failures); return 1; }
  std::printf("all bridge logic tests passed\n");
  return 0;
}

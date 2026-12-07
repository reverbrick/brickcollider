// bc_arp: a pulse arpeggiator of two interlocking voices reading one palette.
// Indexed in the spirit of Caterina Barbieri's patterns: 16 pitches (the palette,
// tuned by the @tuning lines in bc_arp.map; default JUST, root C3) are called by index.
// Voice A and voice B each walk their own window of the palette (LEN slots from FROM,
// by STRIDE, in a SHAPE: forward, reverse, ping-pong, random) at their own clock
// division, so with different lengths the two lines keep phasing into new orders.
// Original patch, core UGens only (runs on scsynth 3.11).
//
// Tone: per voice a hollow organ (square + octave sine) that WAVE turns into two
//   detuned saws (DETUNE), a sine SUB an octave down, through a resonant low-pass
//   (CUTOFF / RESONANCE) that each note opens by ENV and lets fall over DECAY.
//   DRIVE saturates the voice sum. GATE sets each voice's note length, RELEASE the tail.
// MAIN: amp, tempo (60..180 BPM), tuning, transpose, the tone, the delay send (DELAY,
//   FEEDBACK), REVERB, and EVOLVE: at the end of each of its cycles a voice may move its
//   window one palette slot on (chance EVOLVE), so the pattern slowly travels.
// PALETTE: p1..p16, each a step of the tuning over three periods; far left = REST (that
//   index is silent), far right = TIE (no new note: the last note holds). The screen
//   frames the slot voice A is playing.
// VOICES: per voice LEN 1..16, STRIDE 1..15 (coprime to LEN visits every slot), FROM,
//   DIV (a note every 1/2/3/4/6/8 16ths), SHAPE, OCTAVE -2..+2, GATE, LEVEL.
// SPACE: pans and WIDTH, SWING, LINK (voice B's index adds voice A's current slot, so
//   B transposes along A), ACCENT (first note of each cycle louder and brighter),
//   GLIDE, RELEASE, the tempo-synced ping-pong delay (DTIME in 16ths, DTONE), the reverb
//   size and a LOW_CUT on the output.
// Buttons: 1 play, 2 freeze (the delay loop holds what it has), 3 mutate (each voice's
//   window jumps to a random place in the palette; play off/on returns to the knobs),
//   4 fill (hold: a second note between every two 16ths, double-time pulses).
// Sends /step (voice A's palette slot), /clk (each 16th) and /note (A = track 1,
//   B = track 2) for the screen and MIDI out; ext / t_clk follow an external clock.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count); whole-number knobs round like the screen.
// Compile: sclang bc_arp.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_arp.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_arp.map").split($\n)
	.select { |l| l.beginsWith("@") }
	.collect { |l| l.split($ ).reject(_.isEmpty) };
var get = { |key, default| var e = cfg.detect { |d| d[0] == ("@" ++ key) }; if(e.notNil) { e[1].asFloat } { default } };
var root = get.("root", 48), octaves = get.("octaves", 3).asInteger;
var restT = get.("rest", 0.03), tieT = get.("tie", 0.97);
// tunings: @tuning NAME v1 v2 ... period, values as ratios (6/5) or cents, the last value
// repeats the table (2/1 = octave); @tuning NAME alone = FREE (continuous pitch).
// @scale NAME degrees = a 12-TET subset. Each becomes [steps in cents, period].
var cents = { |t| if(t.includes($/)) { var ab = t.split($/).collect(_.asFloat); 1200 * (ab[0] / ab[1]).log2 } { t.asFloat } };
var scales = cfg.select { |d| (d[0] == "@scale") or: { d[0] == "@tuning" } }.collect { |d|
	if(d[0] == "@scale") { [d.copyToEnd(2).collect { |x| x.asFloat * 100 }, 1200] } {
		var v = d.copyToEnd(2).collect(cents);
		if(v.size > 1) { [v.drop(-1), v.last] } { [[], 1200] }
	}
};
// one table row per tuning: the cents of every step over all the periods (FREE: none)
var rows = scales.collect { |sc| var l = sc[0].size; (l * octaves).collect { |d| (sc[1] * (d div: l)) + sc[0][d % l] } };
var rowLen = rows.collect(_.size).maxItem.max(1);
var table = rows.collect { |r| r ++ (0 ! (rowLen - r.size)) }.flat;
var lens = rows.collect(_.size);
var justIdx = scales.detectIndex { |sc| sc[0].size == 12 and: { (sc[0][4] - 386.3).abs < 1 } } ? 0;
// a knob that picks one of n choices: the same arithmetic as the screen
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
var ch = { |i, n| (i + 0.5) / n };                          // knob value of choice i of n
var int = { |x, lo, hi| (x - lo) / (hi - lo) };             // knob value of whole number x
// default palette, JUST steps from C3: a minor field with a ninth and an eleventh
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
var palDegs = [0, 7, 10, 12, 15, 19, 22, 24, 3, 14, 17, 26, 27, 31, 5, 2];
var specs = [
	[\amp, 0.5, 0.1], [\tempo, int.(118, 60, 180), 0], [\tuning, ch.(justIdx, scales.size), 0], [\transpose, 0.5, 0],
	[\cutoff, 0.42, 0.1], [\resonance, 0.35, 0.1], [\env, 0.5, 0.05], [\decay, 0.35, 0.05],
	[\wave, 0.55, 0.1], [\detune, 0.3, 0.1], [\sub, 0.25, 0.1], [\drive, 0.25, 0.1],
	[\delay, 0.35, 0.1], [\feedback, 0.45, 0.1], [\reverb, 0.3, 0.1], [\evolve, 0.15, 0],
	[\va_len, int.(6, 1, 16), 0], [\va_stride, int.(1, 1, 15), 0], [\va_from, int.(1, 1, 16), 0], [\va_div, ch.(0, 6), 0],
	[\va_shape, ch.(0, 4), 0], [\va_octave, int.(0, -2, 2), 0], [\va_gate, 0.5, 0], [\va_level, 0.8, 0.1],
	[\vb_len, int.(5, 1, 16), 0], [\vb_stride, int.(2, 1, 15), 0], [\vb_from, int.(4, 1, 16), 0], [\vb_div, ch.(2, 6), 0],
	[\vb_shape, ch.(2, 4), 0], [\vb_octave, int.(0, -2, 2), 0], [\vb_gate, 0.6, 0], [\vb_level, 0.6, 0.1],
	[\va_pan, 0.35, 0.1], [\vb_pan, 0.68, 0.1], [\width, 0.8, 0.1], [\swing, 0, 0],
	[\link, ch.(0, 2), 0], [\accent, 0.4, 0], [\glide, 0, 0], [\release, 0.35, 0],
	[\dtime, ch.(2, 6), 0], [\dtone, 0.55, 0.1], [\rev_size, 0.8, 0.1], [\low_cut, 0.15, 0.1]
] ++ 16.collect { |i| [("p" ++ (i + 1)).asSymbol, stepV.(palDegs[i]), 0] };
// a light reverb (Schroeder: two combs into two allpasses per side), far cheaper than
// FreeVerb2; mono in, stereo out; SIZE sets the decay (0.4..5 s)
var room = { |in, size|
	var x = HPF.ar(OnePole.ar(in, 0.4), 150);
	var c = CombN.ar(x, 0.05, [0.0297, 0.0371, 0.0411, 0.0437], size.linexp(0, 1, 0.4, 5, nil)) * 0.3;
	[c[0] + c[2], c[1] + c[3]].collect { |y, i|
		AllpassN.ar(AllpassN.ar(y, 0.01, [0.0050, 0.0061][i], 0.1), 0.01, [0.0017, 0.0023][i], 0.04)
	}
};
var def;

def = SynthDef(\bc_arp, { |out = 0, play = 0, freeze = 0, fill = 0, t_mutate = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var pal, tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, rootS, decode;
	var bpm, reset, raw, rate, rawN, clock, tick, step16, mutOn, slotA, voices, wetIn, dry;
	var send, in, wet, verb, sig, fz, cutK, relT, ev, acc, wave, det, subA, sw;
	specs.do { |s, i| k[s[0]] = kv[i] };
	pal = 16.collect { |i| k[("p" ++ (i + 1)).asSymbol] };

	// tuning: which table row; FREE (an empty row) = continuous over the octaves
	tab = LocalBuf.newFrom(table);
	sIdx = pick.(k[\tuning], scales.size);
	len = Select.kr(sIdx, lens);
	isFree = len < 1;
	nn = len.max(1);
	nnK = nn / (tieT - restT);
	nnB = nnK * restT.neg;
	nnM1 = nn - 1;
	freeK = octaves * 1200 / (tieT - restT);
	freeB = freeK * restT.neg;
	base = sIdx * rowLen;
	rootS = root + (k[\transpose] * 24).round - 12;
	decode = { |v|                                            // -> midi note
		var dd = v.madd(nnK, nnB).floor.clip(0, nnM1);           // the screen's clamp
		var c = Select.kr(isFree, [BufRd.kr(1, tab, base + dd, 0, 1), v.madd(freeK, freeB)]);
		c.madd(0.01, rootS)
	};

	// clock: internal 16ths, or external (t_clk from MIDI clock in); swing delays every
	// second 16th; fill adds a note halfway between 16ths
	bpm = 60 + (k[\tempo] * 120).round;
	reset = 1 - play;
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	step16 = rate.reciprocal;
	rawN = PulseCount.kr(raw, reset);
	clock = (raw * (rawN % 2)) + TDelay.kr(raw * (1 - (rawN % 2)), k[\swing] * 0.5 * step16);
	clock = clock + TDelay.kr(clock * fill, 0.5 * step16);
	tick = PulseCount.kr(clock, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out
	mutOn = PulseCount.kr(t_mutate, reset) > 0;               // play off/on undoes mutate

	cutK = k[\cutoff].linexp(0, 1, 80, 9000, nil);
	relT = k[\release].linexp(0, 1, 0.01, 1.5, nil);
	ev = k[\evolve].squared;
	acc = k[\accent];
	wave = k[\wave];
	det = k[\detune].squared * 0.02;
	subA = k[\sub].squared * 0.8;

	voices = [\va, \vb].collect { |pre, ti|
		var g = { |n| k[(pre ++ "_" ++ n).asSymbol] };
		var dv = Select.kr(pick.(g.(\div), 6), [1, 2, 3, 4, 6, 8]);
		var vclk = clock * ((tick % dv) < 1);
		var vlen = 1 + (g.(\len) * 15).round;
		var st = 1 + (g.(\stride) * 14).round;
		var from = (g.(\from) * 15).round;
		var c = PulseCount.kr(vclk, reset) - 1;
		var shp = pick.(g.(\shape), 4);
		var ppLen = (2 * vlen - 2).max(1);
		var cyc = Select.kr(shp, [vlen, vlen, ppLen, vlen]);
		var m = c.max(0) % cyc;
		var q = Select.kr(shp, [m, vlen - 1 - m, Select.kr(m < vlen, [ppLen - m, m]), TIRand.kr(0, 15, vclk) % vlen]);
		var first = m < 1;
		var wrap = vclk * first * (c > 0);
		// EVOLVE: at a cycle's end the window may move one slot on (reset by play)
		var drift = PulseCount.kr(wrap * (TRand.kr(0, 1, wrap) < ev), reset);
		var mut = TIRand.kr(1, 15, t_mutate) * mutOn;
		var lnk = if(ti == 1) { slotA * pick.(k[\link], 2) } { 0 };
		var slot = ((q * st) % vlen + from + drift + mut + lnk) % 16;
		var v = Select.kr(slot, pal);
		var isRest = v < restT, isTie = v > tieT;
		var trig = vclk * (1 - isRest) * (1 - isTie);
		var midi = Latch.kr(decode.(v) + (12 * ((g.(\octave) * 4).round - 2)), trig);
		var stepDur = dv * step16;
		var glen = g.(\gate).linexp(0, 1, 0.08, 2, nil) * stepDur;
		// gate: a note opens it for GATE, a TIE extends it, a REST cuts it; a new note dips
		// it for one block so the envelope retriggers
		var timer = EnvGen.kr(Env([0, 1, 1, 0], [0, 1, 0]), trig + (vclk * isTie), timeScale: glen);
		var cut = SetResetFF.kr(vclk * isRest, trig + (vclk * isTie));
		var gate = timer * (1 - cut) * (1 - trig);
		var accV = Latch.kr(first * acc, trig);                   // 0..1 on cycle starts
		var vel = 0.7 + (accV * 0.6);
		var fenv = EnvGen.kr(Env.perc(0.002, k[\decay].linexp(0, 1, 0.04, 1.2, nil), 1, -4), trig);
		var aenv = EnvGen.ar(Env.adsr(0.003, 0.2, 0.75, relT), gate);
		var f = midi.midicps.lag(k[\glide].squared * 0.4);
		var organ = Pulse.ar(f, 0.5, 0.6) + SinOsc.ar(f * 2, 0, 0.4);
		var saws = Saw.ar([f, f * (1 + det)]).sum * 0.5;
		var osc = organ + ((saws - organ) * wave) + SinOsc.ar(f * 0.5, 0, subA);
		var fc = (cutK * (1 + (fenv * (k[\env] * 12 + (accV * 3))))).clip(30, 16000);
		var sigV = RLPF.ar(osc, fc, k[\resonance].linlin(0, 1, 0.9, 0.08, nil)) * aenv * (g.(\level) * vel);
		if(ti == 0) {
			slotA = slot;
			SendReply.kr(trig, '/step', slot);                    // screen: frame A's slot
		};
		SendReply.kr(trig, '/note', [ti, midi, 0, 0, 1, glen, (vel * 90).clip(1, 127)]);
		Pan2.ar(sigV, (g.(\pan) * 2 - 1) * k[\width])
	};
	dry = voices.sum;
	dry = (dry * k[\drive].linexp(0, 1, 0.6, 6, nil)).tanh * k[\drive].linexp(0, 1, 0.55, 0.3, nil);

	// tempo-synced ping-pong delay; freeze holds the loop
	fz = freeze.lag(0.05);
	send = dry * k[\delay];
	in = LocalIn.ar(2);
	wet = DelayL.ar((send * (1 - fz)) + (in * ((k[\feedback] * 0.92) + ((0.999 - (k[\feedback] * 0.92)) * fz))), 2,
		(Select.kr(pick.(k[\dtime], 6), [1, 2, 3, 4, 6, 8]) * step16).clip(0.02, 2).lag(0.3));
	wet = OnePole.ar(wet, (k[\dtone].linexp(0, 1, 800, 16000, nil) * (-2pi / SampleRate.ir)).exp);   // DTONE
	wet = LeakDC.ar(wet).tanh;
	LocalOut.ar(wet.reverse);
	sig = dry + wet;
	verb = room.(sig.sum, k[\rev_size]) * k[\reverb];
	// the low cut (15 Hz and up) also keeps DC out
	sig = HPF.ar(sig + verb, k[\low_cut].linexp(0, 1, 15, 400, nil));
	Out.ar(out, (sig * (k[\amp] * 2)).tanh);
});
("bc_arp: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

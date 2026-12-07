// bc_acid: a monophonic resonant bass sequencer: 16 steps that call a palette of 16
// pitches (tuned by the @tuning lines in bc_acid.map; default JUST, root C2), each step
// with its own accent and slide, through a four-pole resonant low-pass with envelope
// and drive. Original patch, core UGens only (runs on scsynth 3.11).
//
// Voice: a saw or square (WAVE) through a ladder low-pass (MoogFF: CUTOFF, RESONANCE up
//   to the edge of self-oscillation), opened by an envelope at each new note (ENV,
//   DECAY), then DRIVE (tanh). GATE = how long a plain note sounds (of its 16th).
// Accent: the step plays louder, its envelope opens further and falls faster; accents
//   in a row stack up (the filter climbs) by ACCENT.
// Slide: a step marked SLD holds its note into the next step: the next note does not
//   attack again, its pitch glides there over SLIDE. A TIE step holds the last note;
//   a REST cuts it.
// PALETTE: p1..p16, each a step of the tuning over three periods (REST far left, TIE far
//   right, like the sequence). SEQUENCE: s1..s16, each a palette slot (1-16), or REST /
//   TIE. LENGTH plays the first 1..16 steps. Edit a slot to re-pitch every step using it.
// STEPS: m1..m16, per step - / ACC / SLD / A+S (accent and slide).
// MAIN: amp, tempo (60..180 BPM), tuning, transpose, the filter, accent, drive, wave,
//   slide time, length, gate, DELAY (send and feedback of a dotted-eighth ping-pong
//   echo, synced to the clock) and REVERB.
// Buttons: 1 play, 2 freeze (the echo holds what it has), 3 mutate (about a third of the
//   steps jump an octave up or down; again for new ones; play off/on returns to the
//   knobs), 4 throw (hold: everything goes into the echo with more feedback, dub style).
// Sends /step (the palette slot playing), /seq (the step), /clk (each 16th) and /note
//   (track 1) for the screen and MIDI out; ext / t_clk follow an external MIDI clock.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count); whole-number knobs round like the screen.
// Compile: sclang bc_acid.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_acid.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_acid.map").split($\n)
	.select { |l| l.beginsWith("@") }
	.collect { |l| l.split($ ).reject(_.isEmpty) };
var get = { |key, default| var e = cfg.detect { |d| d[0] == ("@" ++ key) }; if(e.notNil) { e[1].asFloat } { default } };
var root = get.("root", 36), octaves = get.("octaves", 3).asInteger;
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
// default palette, JUST steps from C2; default line over it (slots 0-based, R rest, T tie)
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
var palDegs = [0, 12, 3, 7, 10, 15, 5, 24, 19, 22, 2, 14, 17, 8, 27, 31];
var seqSlots = [0, 0, 1, \R, 2, 3, 0, 4, \T, 1, 0, 5, 3, \R, 1, 6];
var slotV = { |s| if(s == \R) { 0 } { if(s == \T) { 1 } { restT + ((s + 0.5) / 16 * (tieT - restT)) } } };
// per step: 0 -, 1 ACC, 2 SLD, 3 A+S
var mods = [1, 0, 2, 0, 0, 1, 0, 2, 0, 3, 0, 0, 1, 2, 0, 0];
// a light reverb (Schroeder: two combs into two allpasses per side), far cheaper than
// FreeVerb2; mono in, stereo out; SIZE sets the decay (0.4..5 s)
var room = { |in, size|
	var x = HPF.ar(OnePole.ar(in, 0.4), 150);
	var c = CombN.ar(x, 0.05, [0.0297, 0.0371, 0.0411, 0.0437], size.linexp(0, 1, 0.4, 5, nil)) * 0.3;
	[c[0] + c[2], c[1] + c[3]].collect { |y, i|
		AllpassN.ar(AllpassN.ar(y, 0.01, [0.0050, 0.0061][i], 0.1), 0.01, [0.0017, 0.0023][i], 0.04)
	}
};
var specs = [
	[\amp, 0.5, 0.1], [\tempo, int.(124, 60, 180), 0], [\tuning, ch.(justIdx, scales.size), 0], [\transpose, 0.5, 0],
	[\cutoff, 0.3, 0.05], [\resonance, 0.6, 0.05], [\env, 0.55, 0.05], [\decay, 0.4, 0],
	[\accent, 0.5, 0], [\drive, 0.35, 0.1], [\wave, ch.(0, 2), 0], [\slide, 0.35, 0],
	[\length, int.(16, 1, 16), 0], [\gate, 0.7, 0], [\delay, 0.25, 0.1], [\reverb, 0.15, 0.1]
] ++ 16.collect { |i| [("p" ++ (i + 1)).asSymbol, stepV.(palDegs[i]), 0] }
	++ 16.collect { |i| [("s" ++ (i + 1)).asSymbol, slotV.(seqSlots[i]), 0] }
	++ 16.collect { |i| [("m" ++ (i + 1)).asSymbol, ch.(mods[i], 4), 0] };
var def;

def = SynthDef(\bc_acid, { |out = 0, play = 0, freeze = 0, throw = 0, t_mutate = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var pal, seq, mod, tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, rootS, decode;
	var bpm, reset, raw, rate, clock, tick, step16, mutOn, pos, sv, sRest, sTie, slot, v, isRest, isTie, isNote;
	var nextTie, mv, accRaw, sldRaw, sldNow, prevSld, noteTrig, pitchTrig, octJ, midi, glideT, freq, glen, timer, cut, gate;
	var accOn, accCharge, fenv, aenv, osc, fc, res, sig, fz, thr, send, in, wet, fb;
	specs.do { |s, i| k[s[0]] = kv[i] };
	pal = 16.collect { |i| k[("p" ++ (i + 1)).asSymbol] };
	seq = 16.collect { |i| k[("s" ++ (i + 1)).asSymbol] };
	mod = 16.collect { |i| k[("m" ++ (i + 1)).asSymbol] };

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

	// clock: internal 16ths, or external (t_clk from MIDI clock in)
	bpm = 60 + (k[\tempo] * 120).round;
	reset = 1 - play;
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	step16 = rate.reciprocal;
	clock = raw;
	tick = PulseCount.kr(clock, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out
	mutOn = PulseCount.kr(t_mutate, reset) > 0;               // play off/on undoes mutate

	// the step: a sequence value names a palette slot, or REST / TIE
	pos = tick.max(0) % (1 + (k[\length] * 15).round);
	sv = Select.kr(pos, seq);
	sRest = sv < restT;
	sTie = (sv > tieT) * (1 - sRest);
	slot = pick.((sv - restT) / (tieT - restT), 16);
	v = Select.kr(slot, pal);
	isRest = max(sRest, (v < restT) * (1 - sTie));
	isTie = max(sTie, v > tieT) * (1 - isRest);
	isNote = (1 - isRest) * (1 - isTie);
	mv = pick.(Select.kr(pos, mod), 4);                       // - ACC SLD A+S
	accRaw = mv % 2;
	sldRaw = mv > 1.5;

	// a TIE on the next step: this note holds through to it
	nextTie = {
		var n = Select.kr((pos + 1) % (1 + (k[\length] * 15).round), seq);
		var nv = Select.kr(pick.((n - restT) / (tieT - restT), 16), pal);
		Latch.kr((n > tieT) + ((n >= restT) * (nv > tieT)), clock) > 0
	}.value;

	// slide: the flag of the step before decides whether this note attacks
	sldNow = Latch.kr(sldRaw * (1 - isRest), clock);
	prevSld = Latch.kr(Delay1.kr(sldNow), clock);
	pitchTrig = clock * isNote;
	noteTrig = pitchTrig * (1 - prevSld);
	octJ = Select.kr(pos, 16.collect { (TRand.kr(0, 1, t_mutate) < 0.35) * TIRand.kr(-1, 1, t_mutate) * 12 }) * mutOn;
	midi = Latch.kr(decode.(v) + octJ, pitchTrig);
	glideT = Latch.kr(prevSld * k[\slide].linexp(0, 1, 0.02, 0.4, nil), pitchTrig);
	freq = midi.lag(glideT).midicps;

	// gate: a note opens it for GATE of the step (a SLD step, or one before a TIE: into the
	// next step), a TIE extends it, a REST cuts it; a new attack dips it for one block
	glen = Select.kr(max(sldNow, nextTie), [k[\gate].linexp(0, 1, 0.1, 1, nil), 1.15]) * step16;
	timer = EnvGen.kr(Env([0, 1, 1, 0], [0, 1, 0]), clock * (1 - isRest), timeScale: glen);
	cut = SetResetFF.kr(clock * isRest, clock * (1 - isRest));
	gate = timer * (1 - cut) * (1 - noteTrig);

	// accent: louder, the envelope deeper and shorter; accents in a row stack up
	accOn = Latch.kr(accRaw, pitchTrig) * k[\accent];
	accCharge = Decay.kr(noteTrig * accOn, 0.5).min(2);
	fenv = EnvGen.kr(Env.perc(0.003, k[\decay].linexp(0, 1, 0.05, 1.5, nil) * (1 - (accOn * 0.5)), 1, -4), noteTrig);
	aenv = EnvGen.ar(Env.adsr(0.002, 0.5, 0.7, 0.012), gate);
	osc = Select.ar(pick.(k[\wave], 2), [Saw.ar(freq), Pulse.ar(freq, 0.5)]);
	fc = (k[\cutoff].linexp(0, 1, 60, 5000, nil)
		* (2 ** ((fenv * (k[\env] * 5 + (accOn * 1.5))) + (accCharge * 1.2)))).clip(30, 16000);
	res = k[\resonance] * 3.6;
	sig = MoogFF.ar(osc, fc, res) * (1 + (res * 0.5));
	sig = sig * aenv * (0.75 + (accOn * 0.8));
	sig = (sig * k[\drive].linexp(0, 1, 1, 10, nil)).tanh * k[\drive].linexp(0, 1, 0.7, 0.35, nil);
	sig = LeakDC.ar(sig);

	SendReply.kr(pitchTrig, '/step', slot);                   // screen: the palette slot
	SendReply.kr(clock, '/seq', pos);                          // screen: the step
	SendReply.kr(pitchTrig, '/note', [0, midi, 0, 0, 1, glen, (0.6 + (accOn * 0.4)) * 127]);

	// dotted-eighth ping-pong echo; throw sends everything in, freeze holds the loop
	fz = freeze.lag(0.05);
	thr = throw.lag(0.05);
	send = sig * (k[\delay] + thr).min(1);
	fb = ((k[\delay] * 0.6) + (thr * 0.25)).min(0.85);
	in = LocalIn.ar(2);
	wet = DelayC.ar(([send, 0] * (1 - fz)) + (in * (fb + ((0.999 - fb) * fz))), 1.5, (step16 * 3).clip(0.05, 1.5).lag(0.3));
	wet = LPF.ar(HPF.ar(wet, 90), 3500).tanh;
	LocalOut.ar(wet.reverse);
	sig = sig ! 2 + wet;
	sig = sig + (room.(sig.sum, 0.5) * k[\reverb]);
	Out.ar(out, (HPF.ar(sig, 20) * (k[\amp] * 0.9)).tanh);
});
("bc_acid: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

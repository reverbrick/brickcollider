// bc_organ: an additive organ of four pulsing voices, in the spirit of Caterina
// Barbieri's organ pieces: a palette of pitches in the current tuning (the @tuning
// lines in bc_organ.map; default JUST, root C3), called by index in a slowly
// permuting order, each voice pulsing at its own rate against the others, through a
// rotary speaker and a room. Original patch, core UGens only (runs on scsynth 3.11).
//
// Tone: eight drawbars, sine partials at the organ footages 16' 8' 5 1/3' 4' 2 2/3' 2'
//   1 3/5' 1 1/3' (ratios 0.5 1 1.5 2 3 4 5 6). PARTIALS HARM = pure harmonics, TUNED =
//   each partial moved to the nearest step of the current tuning (JUST barely moves,
//   12TET is tempered, SLENDRO / PELOG / BP turn the organ into a gamelan-ish
//   instrument; FREE = harmonics). CLICK = key click at every note, PERC = a decaying
//   2 2/3' + 4' accent (PERC_DECAY), DRIVE = tanh overdrive, TONE = low-pass.
// Pulses: the clock (TEMPO) runs 16ths; each voice (VOICES page) plays on every DIV
//   16ths (1..16), holding its note for GATE of that time (1 = legato), at LEVEL;
//   DENSITY = chance a pulse plays. OFFS starts the voice OFFS places along the walk.
// Palette: p1..p8 as steps of the tuning over three periods (far left = REST: the
//   pulse is silent, far right = TIE: the previous note holds through). Every voice
//   counts its own pulses and takes palette slots from one walk: SIZE slots, STRIDE,
//   PERM = one of 8 fixed orders; at the end of each cycle of voice 1 the order moves to
//   the next one with chance DRIFT, so the same few notes keep phasing into new orders.
//   OCT shifts each voice by an octave.
// Rotary: ROTOR = depth of the rotating horn (amplitude + doppler) and drum (amplitude),
//   SLOW_RATE / FAST_RATE = the two speeds (button 2 switches; the rotor speeds up and slows down
//   with inertia). Then a light room (REVERB, REV_SIZE).
// Buttons: 1 play (fades over FADE), 2 fast (rotor speed), 3 mutate (next order now),
//   4 hold (hold: every voice sustains its note: a held chord).
// MIDI: /note per voice note (voices 1-3 on tracks 1-3, voice 4 on track 3), /clk on
//   each 16th, /step frames the palette slot voice 1 plays. EXT clock: t_clk.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_organ.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_organ.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_organ.map").split($\n)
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
var choice = { |i, n| (i + 0.5) / n };
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
// drawbar ratios, and per tuning the same partials moved to the nearest step (TUNED)
var bars = [\bar_16, \bar_8, \bar_5, \bar_4, \bar_3, \bar_2, \bar_1_6, \bar_1_3];
var ratios = [0.5, 1, 1.5, 2, 3, 4, 5, 6];
var snap = { |sc, r|
	var c = 1200 * r.log2;
	if(sc[0].isEmpty) { r } {
		var cands = (-2..4).collect { |n| sc[0].collect { |s| s + (n * sc[1]) } }.flat;
		2 ** (cands.minItem { |x| (x - c).abs } / 1200)
	}
};
var tuned = scales.collect { |sc| ratios.collect { |r| snap.(sc, r) } };
// default palette (JUST from C3): C3 Eb3 G3 Bb3 C4 D4 Eb4 G4
var palDegs = [0, 3, 7, 10, 12, 14, 15, 19];
// 8 orders for every size 1..8: order 0 is in order, 1-7 fixed shuffles
var perms = {
	thisThread.randSeed = 303;
	8.collect { |p| (1..8).collect { |k| var o = (0..k - 1); if(p > 0) { o = o.scramble }; o ++ (0 ! (8 - k)) } }.flat
}.value;
var divs = [1, 2, 3, 4, 6, 8, 12, 16];
// voices: div index, gate, offset, level, octave
var vDef = [[3, 0.6, 0, 0.8, -1], [2, 0.55, 2, 0.6, 0], [1, 0.45, 4, 0.5, 0], [7, 0.95, 1, 0.45, 1]];
// a light room (much cheaper than FreeVerb2): two allpass diffusers into four delay
// lines mixed by a Hadamard matrix, damped; fb = the lines from LocalIn. -> [stereo, lines]
var room = { |inSt, fb, size|
	var m = HPF.ar(inSt.sum * 0.5, 150), a, b, c, d, x, lines, g = size.linlin(0, 1, 0.55, 0.94, nil);
	m = AllpassN.ar(AllpassN.ar(m, 0.02, 0.0127, 0.35), 0.02, 0.0073, 0.25);
	#a, b, c, d = fb;
	x = [a + b + c + d, a - b + c - d, a + b - c - d, a - b - c + d] * (0.5 * g);
	lines = DelayN.ar(x + [m, m.neg, m, m.neg], 0.1, [0.0297, 0.0371, 0.0411, 0.0437] * size.linlin(0, 1, 0.8, 2.2, nil));
	lines = OnePole.ar(lines, 0.45);
	[[lines[0] + lines[2], lines[1] + lines[3]] * 0.7, lines]
};
// knob controls: [name, default, lag]; lag 0 for steps and choices
var specs = [
	[\amp, 0.5, 0.1], [\tuning, choice.(justIdx, scales.size), 0], [\transpose, 0.5, 0], [\tempo, 0.5, 0.1],
	[\click, 0.35, 0.1], [\perc, 0.3, 0.1], [\perc_decay, 0.4, 0], [\drive, 0.25, 0.1],
	[\rotor, 0.6, 0.1], [\slow_rate, 0.4, 0.1], [\fast_rate, 0.6, 0.1], [\reverb, 0.4, 0.1],
	[\attack, 0.15, 0], [\release, 0.3, 0], [\density, 1.0, 0.05], [\drift, 0.3, 0],
] ++ bars.collect { |b, i| [b, [0.6, 0.9, 0.5, 0.7, 0.35, 0.5, 0.2, 0.25][i], 0.05] } ++ [
	[\partials, choice.(0, 2), 0], [\tone, 0.75, 0.1], [\width, 0.8, 0.1], [\rev_size, 0.75, 0.1],
	[\fade, 0.3, 0],
] ++ 8.collect { |i| [("p" ++ (i + 1)).asSymbol, stepV.(palDegs[i]), 0] } ++ [
	[\size, 1.0, 0], [\stride, 0, 0], [\perm, 0, 0], [\spare, 0, 0]
] ++ 4.collect { |v| ["v%_oct".format(v + 1).asSymbol, (vDef[v][4] + 1) / 2, 0] }
++ 4.collect { |v| var d = vDef[v]; var n = v + 1; [
	["v%_div".format(n).asSymbol, choice.(d[0], 8), 0], ["v%_gate".format(n).asSymbol, d[1], 0],
	["v%_offs".format(n).asSymbol, d[2] / 7, 0], ["v%_level".format(n).asSymbol, d[3], 0.05]
] }.flatten(1);
var def;
specs = specs.reject { |s| s[0] == \spare };

def = SynthDef(\bc_organ, { |out = 0, play = 0, fast = 0, hold = 0, t_mutate = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, rootS, decode, pal;
	var playEnv, bpm, raw, rate, reset, tick, sz, st, permBuf, pSel, mutN, wrap1, evo, holdL;
	var ratio, amps, norm, att, rel, pdec, clickT, sig, organ, low, high, spd, ph, dep, l, r;
	var mix, in, verb;
	specs.do { |s, i| k[s[0]] = kv[i] };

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
		var dd = v.madd(nnK, nnB).floor.clip(0, nnM1);
		var cc = Select.kr(isFree, [BufRd.kr(1, tab, base + dd, 0, 1), v.madd(freeK, freeB)]);
		cc.madd(0.01, rootS)
	};
	pal = 8.collect { |i| k[("p" ++ (i + 1)).asSymbol] };

	playEnv = Lag3UD.kr(play, *(k[\fade].linexp(0, 1, 0.1, 20, nil) * [0.5, 0.8])).squared;

	// clock: internal, or external 16ths (t_clk, sent by bcknobs from MIDI clock in)
	bpm = k[\tempo].linlin(0, 1, 40, 200, nil);
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	reset = 1 - play;
	tick = PulseCount.kr(raw, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out

	// the walk: SIZE slots by STRIDE in order PERM (+ drift + mutate)
	sz = 1 + (k[\size] * 7).round;
	st = 1 + (k[\stride] * 6).round;
	permBuf = LocalBuf.newFrom(perms);
	mutN = PulseCount.kr(t_mutate);
	wrap1 = LocalIn.kr(1);                                    // voice 1 finished a cycle (a block ago)
	evo = PulseCount.kr(wrap1 * (TRand.kr(0, 1, wrap1) < k[\drift]));
	pSel = ((k[\perm] * 7).round + evo + mutN) % 8;
	holdL = Lag3UD.kr(hold, 0.02, 0.3);

	// partials: harmonic or moved to the tuning; drawbar levels
	ratio = ratios.collect { |rr, i| Select.kr(pick.(k[\partials], 2), [rr, Select.kr(sIdx, tuned.collect(_[i]))]) };
	amps = bars.collect { |b| k[b].squared };
	norm = amps.sum.max(1).sqrt.reciprocal * 0.18;
	att = k[\attack].linexp(0, 1, 0.003, 1, nil);
	rel = k[\release].linexp(0, 1, 0.01, 3, nil);
	pdec = k[\perc_decay].linexp(0, 1, 0.05, 1.5, nil);

	clickT = 0;
	sig = 4.collect { |v|
		var n = v + 1, vk = { |name| k["v%_%".format(n, name).asSymbol] };
		var dv = Select.kr(pick.(vk.(\div), 8), divs);
		var stepDur = dv / rate;
		var tclk = raw * ((tick % dv) < 1);
		var go = tclk * (TRand.kr(0, 1, tclk) < k[\density]);
		var c = PulseCount.kr(go, reset) - 1;
		var m = c.max(0) % sz;
		var w = (((m + (vk.(\offs) * 7).round) % sz) * st) % sz;
		var slot = BufRd.kr(1, permBuf, (pSel * 8 + (sz - 1)) * 8 + w, 0, 1);
		var vv = Select.kr(slot, pal);
		var isRest = vv < restT, isTie = vv > tieT;
		var trg = go * (1 - isRest) * (1 - isTie);
		var glen = vk.(\gate).linlin(0, 1, 0.05, 1, nil) * stepDur;
		var timer = EnvGen.kr(Env([0, 1, 1, 0], [0, 1, 0]), trg + (go * isTie), timeScale: glen);
		var gate = (timer * (1 - trg)).max(holdL);         // a new note dips one block: retrigger
		var oct = ((vk.(\oct) * 2).round - 1) * 12;
		var midi = Latch.kr(decode.(vv) + oct, trg + Impulse.kr(0));
		var f = midi.midicps;
		var env = EnvGen.kr(Env.asr(att, 1, rel), gate);
		var pe = EnvGen.kr(Env.perc(0.002, pdec), trg) * k[\perc];
		var a = amps.collect { |aa, i| if((i == 3) or: { i == 4 }) { aa + pe } { aa } };
		if(v == 0) {
			LocalOut.kr(go * (m < 1) * (c > 0));
			SendReply.kr(trg, '/step', slot);
		};
		SendReply.kr(trg, '/note', [[0, 1, 2, 2][v], midi, 0, 0, 1, glen, (vk.(\level) * 110).clip(1, 127)]);
		clickT = clickT + trg;
		SinOsc.ar((ratio * f).min(18000), 0, a).sum * (env * vk.(\level))
	}.sum * norm;

	// key click: a short burst of filtered noise at every note
	organ = sig + (HPF.ar(WhiteNoise.ar, 2500) * EnvGen.ar(Env.perc(0.0005, 0.012), clickT.min(1)) * k[\click].squared * 0.4);
	organ = (organ * k[\drive].linexp(0, 1, 1, 8, nil)).tanh * k[\drive].linexp(0, 1, 1, 0.45, nil);
	organ = LPF.ar(organ, k[\tone].linexp(0, 1, 500, 16000, nil));

	// rotary: the horn (highs) turns at the speed, with doppler and amplitude; the drum
	// (lows) turns a little slower, amplitude only. Inertia: speeding up 1.5 s, down 3 s
	spd = Lag3UD.kr(Select.kr(fast, [k[\slow_rate].linexp(0, 1, 0.1, 2, nil), k[\fast_rate].linexp(0, 1, 3, 9, nil)]), 1.5, 3);
	dep = k[\rotor];
	low = LPF.ar(organ, 800);
	high = organ - low;
	ph = SinOsc.kr(spd, [0, 0.5pi]);                          // horn: sin and cos
	l = DelayL.ar(high, 0.005, (0.0015 + (ph * dep * 0.0007)).clip(0.0001, 0.004)) * (1 + (ph * dep * 0.4));
	r = 2.collect { |i| var d = SinOsc.kr(spd * 0.87, i * pi); low * (1 + (d * dep * 0.25)) };
	mix = [l[0] + r[0], l[1] + r[1]];
	mix = [mix[0] + (mix[1] * (1 - k[\width])), mix[1] + (mix[0] * (1 - k[\width]))] * (2 - k[\width]).reciprocal;

	in = LocalIn.ar(4);
	verb = room.(mix, in, k[\rev_size]);
	LocalOut.ar(verb[1]);
	Out.ar(out, (LeakDC.ar(mix + (verb[0] * k[\reverb])) * (k[\amp] * playEnv)).tanh);
});
("bc_organ: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

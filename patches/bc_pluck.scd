// bc_pluck: six plucked strings (Karplus-Strong, Pluck) strumming chords from a
// palette of 16 pitches (tuned by the @tuning lines in bc_pluck.map; default JUST,
// root A2), with a generative strum: which strings sound drifts slowly by itself.
// Original patch, core UGens only (runs on scsynth 3.11).
//
// Chords: C1..C4 each name a palette slot as the chord's root (REST = that chord is
//   silent, TIE = keep the chord before). CHORDS of them play in turn, BARS (1/2/4/8
//   bars of 16 16ths) each. A chord is NOTES strings (1..6) on palette slots STACK apart
//   from the root (the default palette is a scale in order, so STACK 2 = thirds);
//   a palette REST mutes that string, a TIE keeps its last pitch.
// Strum: on every euclidean hit (HITS over LEN 16ths, rotated by ROT, through a PROB
//   coin) the strings are plucked one after another, STRUM apart (3..90 ms), in the
//   order DIR: UP, DOWN, ALT (alternating), RAND. Each string plays with a chance of
//   DENSITY, which EVOLVE moves per string on its own slow random curve (EVO_RATE), so
//   the voicing keeps changing. HUMAN = random velocity and timing.
// Sound: a noise burst (BRIGHT = its brightness) into each string; DAMP = damping in
//   the string loop, DECAY = ring time; BODY = three body resonances (BODY_SIZE moves
//   them), SPREAD = the strings fanned out across the stereo field, a light REVERB.
// Buttons: 1 play, 2 mutate (the rhythm turns to a new rotation and the chord to a new
//   inversion; play off/on returns to the knobs), 3 ring (hold: strings ring long and
//   undamped), 4 next (skip to the next chord now).
// Sends /step (the chord's root slot), /seq (the chord, framing C1..C4), /clk (each
//   16th) and /note (track 1, the lowest three strings) for the screen and MIDI out;
//   ext / t_clk follow an external MIDI clock.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count); whole-number knobs round like the screen.
// Compile: sclang bc_pluck.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_pluck.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_pluck.map").split($\n)
	.select { |l| l.beginsWith("@") }
	.collect { |l| l.split($ ).reject(_.isEmpty) };
var get = { |key, default| var e = cfg.detect { |d| d[0] == ("@" ++ key) }; if(e.notNil) { e[1].asFloat } { default } };
var root = get.("root", 45), octaves = get.("octaves", 3).asInteger;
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
// default palette: a dorian scale in order over two octaves (JUST steps from A2), so
// stacking every second slot builds chords in thirds; chords on slots 1, 6, 4, 5
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
var palDegs = [0, 2, 3, 5, 7, 9, 10, 12, 14, 15, 17, 19, 21, 22, 24, 26];
var slotV = { |s| restT + ((s + 0.5) / 16 * (tieT - restT)) };
var chordSlots = [0, 5, 3, 4];
var nStr = 6;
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
	[\amp, 0.5, 0.1], [\tempo, int.(96, 60, 180), 0], [\tuning, ch.(justIdx, scales.size), 0], [\transpose, 0.5, 0],
	[\hits, 5 / 16, 0], [\len, int.(16, 1, 16), 0], [\rot, int.(0, 0, 15), 0], [\prob, 0.8, 0],
	[\strum, 0.45, 0], [\dir, ch.(2, 4), 0], [\damp, 0.35, 0.1], [\decay, 0.5, 0.1],
	[\bright, 0.55, 0.1], [\body, 0.4, 0.1], [\spread, 0.7, 0.1], [\reverb, 0.3, 0.1],
	[\chords, int.(4, 1, 4), 0], [\bars, ch.(1, 4), 0], [\notes, int.(5, 1, 6), 0], [\stack, int.(2, 1, 4), 0],
	[\density, 0.75, 0], [\evolve, 0.5, 0], [\evo_rate, 0.35, 0], [\human, 0.3, 0],
	[\swing, 0.1, 0], [\body_size, 0.5, 0.2], [\rev_size, 0.6, 0.1], [\low_cut, 0.15, 0.1]
] ++ 4.collect { |i| [("c" ++ (i + 1)).asSymbol, slotV.(chordSlots[i]), 0] }
	++ 16.collect { |i| [("p" ++ (i + 1)).asSymbol, stepV.(palDegs[i]), 0] };
var def;

def = SynthDef(\bc_pluck, { |out = 0, play = 0, ring = 0, t_mutate = 0, t_next = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var pal, chords, tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, rootS, decode;
	var bpm, reset, raw, rate, rawN, clock, tick, step16, mutOn, n, kk, hit, cIdx, cv, cRest, cTie, rootSlot;
	var strum, strumT, nNotes, stack, inv, dirI, alt, exc, decT, coef, strings, pitches, mono, bodyS, sig;
	specs.do { |s, i| k[s[0]] = kv[i] };
	pal = 16.collect { |i| k[("p" ++ (i + 1)).asSymbol] };
	chords = 4.collect { |i| k[("c" ++ (i + 1)).asSymbol] };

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
	// second 16th
	bpm = 60 + (k[\tempo] * 120).round;
	reset = 1 - play;
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	step16 = rate.reciprocal;
	rawN = PulseCount.kr(raw, reset);
	clock = (raw * (rawN % 2)) + TDelay.kr(raw * (1 - (rawN % 2)), k[\swing] * 0.5 * step16);
	tick = PulseCount.kr(clock, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out
	mutOn = PulseCount.kr(t_mutate, reset) > 0;               // play off/on undoes mutate

	// rhythm: euclidean HITS over LEN, rotated (mutate turns it), through PROB
	n = 1 + (k[\len] * 15).round;
	kk = (k[\hits] * 16).round.min(n);
	hit = (((((tick % n) + (k[\rot] * 15).round + (TIRand.kr(1, 15, t_mutate) * mutOn)) * kk) % n) < kk);
	strum = clock * hit * (TRand.kr(0, 1, clock) < k[\prob]);

	// the chord: CHORDS of C1..C4 in turn, BARS each; NEXT skips one on
	cIdx = (((tick.max(0) / (16 * Select.kr(pick.(k[\bars], 4), [1, 2, 4, 8]))).floor + PulseCount.kr(t_next, reset))
		% (1 + (k[\chords] * 3).round));
	cv = Select.kr(cIdx, chords);
	cRest = cv < restT;
	cTie = cv > tieT;
	rootSlot = Latch.kr(pick.((cv - restT) / (tieT - restT), 16), strum * (1 - cRest) * (1 - cTie));
	strum = strum * (1 - cRest);
	SendReply.kr(Changed.kr(cIdx) + (strum * (tick < 1)), '/seq', cIdx);
	SendReply.kr(strum, '/step', rootSlot);

	// strum order: UP DOWN ALT RAND; HUMAN loosens the timing
	strumT = k[\strum].linexp(0, 1, 0.003, 0.09, nil);
	nNotes = 1 + (k[\notes] * 5).round;
	stack = 1 + (k[\stack] * 3).round;
	inv = TIRand.kr(0, 3, t_mutate) * mutOn;                    // mutate: a new inversion
	dirI = pick.(k[\dir], 4);
	alt = PulseCount.kr(strum, reset) % 2;

	// excitation: one noise burst source for every string, BRIGHT = its colour
	exc = OnePole.ar(WhiteNoise.ar, k[\bright].linlin(0, 1, 0.92, 0.0, nil));
	decT = k[\decay].linexp(0, 1, 0.6, 12, nil) * (1 + (ring.lag(0.2) * 4));
	coef = k[\damp].linlin(0, 1, 0.05, 0.85, nil) * (1 - (ring.lag(0.2) * 0.7));

	pitches = Array.newClear(nStr);
	strings = nStr.collect { |i|
		var slot = (rootSlot + ((i + inv) * stack)) % 16;
		var v = Select.kr(slot, pal);
		var on = (i < nNotes) * (v >= restT);
		var ord = Select.kr(dirI, [i, nStr - 1 - i, Select.kr(alt, [i, nStr - 1 - i]), TIRand.kr(0, nStr - 1, strum)]);
		// a string plays with a chance of DENSITY, drifting per string by EVOLVE
		var p = (k[\density] + (LFNoise1.kr(k[\evo_rate].linexp(0, 1, 0.01, 0.5, nil) * (1 + (i * 0.17))) * k[\evolve])
			+ (if(i == 0) { 0.25 } { 0 })).clip(0, 1);
		var go = strum * on * (TRand.kr(0, 1, strum) < p);
		var t = TDelay.kr(go, (ord * strumT) + (TRand.kr(0, 0.012, strum) * k[\human]) + 0.0001);
		var midi = Latch.kr(Gate.kr(decode.(v), v <= tieT), t);
		var vel = Latch.kr(1 - (TRand.kr(0, 0.6, t) * k[\human]), t) * (1 - (i * 0.06));
		pitches[i] = Latch.kr(decode.(v), strum);
		Pluck.ar(exc * vel, t, 1 / 25, midi.midicps.reciprocal.clip(1 / 4000, 1 / 25), decT * (1 - (i * 0.05)), coef)
	};
	SendReply.kr(strum, '/note', [0] ++ pitches.copyRange(0, 2) ++ [nNotes.min(3), (decT * 0.3).min(4), 90]);

	// stereo: strings fanned across SPREAD; the body resonates on the mono sum
	sig = strings.collect { |s, i| Pan2.ar(s, [-0.15, 0.45, -0.65, 0.8, -0.9, 0.3][i] * k[\spread]) }.sum;
	mono = strings.sum;
	bodyS = BPF.ar(mono, [98, 203, 415] * k[\body_size].linexp(0, 1, 0.6, 1.6, nil), [0.3, 0.25, 0.3], [1.6, 1.2, 0.8]).sum;
	sig = sig + (bodyS * k[\body].squared * 1.2 ! 2);
	sig = LeakDC.ar(sig) * 0.5;
	sig = sig + (room.(sig.sum, k[\rev_size]) * k[\reverb]);
	Out.ar(out, (HPF.ar(sig, k[\low_cut].linexp(0, 1, 15, 400, nil)) * (k[\amp] * 1.2)).tanh);
});
("bc_pluck: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

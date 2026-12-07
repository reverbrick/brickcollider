// bc_grain: a granular cloud of synthesized grains (GrainFM; no sample files), its
// pitches drawn from a palette of 16 steps of the current tuning (the @tuning lines in
// bc_grain.map; default JUST, root C3). Original patch, core UGens only (scsynth 3.11).
//
// Grains: every grain picks one palette slot at random from a WINDOW of SIZE slots
//   starting at FROM; DRIFT lets that window wander slowly up and down the palette (at
//   DRIFT_RATE), so the cloud moves through registers / chords by itself. A REST slot
//   drops the grain (thinner cloud), a TIE slot repeats the previous grain's pitch.
//   The screen frames the slot the cloud last played (/step, about 6 times a second).
// MAIN: DENSITY grains per second (1..80), LENGTH of a grain (0.02..1.5 s), SCATTER
//   detunes every grain at random (up to +-1 semitone), SHAPE morphs the grain envelope
//   from a soft swell (Hann) to a pluck (a short loud sine grain over a quiet long FM
//   tail: two grain streams started together), FM = brightness (FM index of each grain), SPREAD =
//   stereo spread, TONE a low-pass, SPACE = echo send, REVERB.
// PALETTE: p1..p16, steps of the tuning over three periods; far left REST, far right TIE.
// CLOUD: OCTAVES / OCT_CHANCE throw grains up or down 1-2 periods, FM_RATIO, JITTER
//   (regular pulse to irregular), LEN_RAND (grain length variation), FM_RAND, PAN_CENTER,
//   PAN_MOTION (the cloud's centre wanders), TRANSPOSE, FADE (play fade time),
//   HOLD_LEN (loop length of the hold button), SWELL_AMT / SWELL_TIME (button 4).
// SPACE: ping-pong echo (DELAY_TIME, DELAY_FB, DELAY_TONE), reverb room (REV_SIZE,
//   REV_DAMP), LOW_CUT.
// Buttons: 1 play (fades in / out over FADE), 2 hold: the cloud loops the same HOLD_LEN
//   long pattern of grains (the random generator is reseeded every loop) and the window
//   stops drifting, 3 shuffle: the window jumps to a random place in the palette (press
//   again to jump again), 4 swell (hold): more and longer grains, more space, by SWELL_AMT.
// CPU: grains are the expensive part (a GrainFM grain costs about 3 sines), so LENGTH is
//   shortened when DENSITY x LENGTH would overlap more than 12 grains; at most 16 FM
//   grains + 6 short sine grains (the pluck stream) at once. Everything but the grains,
//   filter, echo and reverb runs at control rate.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_grain.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_grain.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_grain.map").split($\n)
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
var periods = scales.collect(_[1]);
var justIdx = scales.detectIndex { |sc| sc[0].size == 12 and: { (sc[0][4] - 386.3).abs < 1 } } ? 0;
// a knob that picks one of n choices: the same arithmetic as the screen
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
// default palette, JUST steps from C3, ascending: a major pentatonic with sevenths
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
var palDegs = [0, 4, 7, 9, 12, 14, 16, 19, 21, 23, 24, 26, 28, 31, 33, 35];
var intV = { |n, lo, hi| (n - lo) / (hi - lo) };              // value of a :lo..hi knob
var ratios = [0.5, 1, 1.5, 2, 3, 3.5];
// knob controls: [name, default, lag]; lag 0 for steps and choices
var specs = [
	[\amp, 0.5, 0.1], [\tuning, (justIdx + 0.5) / scales.size, 0], [\density, 0.62, 0.2], [\length, 0.6, 0.2],
	[\size, intV.(8, 1, 16), 0], [\from, intV.(3, 1, 16), 0], [\drift, 0.35, 0.1], [\drift_rate, 0.35, 0.1],
	[\scatter, 0.15, 0.1], [\shape, 0.25, 0.1], [\fm, 0.15, 0.1], [\spread, 0.7, 0.1],
	[\tone, 0.7, 0.2], [\space, 0.3, 0.1], [\reverb, 0.4, 0.1], [\fade, 0.4, 0],
	[\octaves, 0.5, 0], [\oct_chance, 0.15, 0], [\fm_ratio, (1 + 0.5) / ratios.size, 0], [\jitter, 0.6, 0.1],
	[\len_rand, 0.4, 0.1], [\fm_rand, 0.3, 0.1], [\pan_center, 0.5, 0.2], [\pan_motion, 0.3, 0.1],
	[\transpose, 0.5, 0], [\hold_len, 0.5, 0], [\swell_amt, 0.7, 0.1], [\swell_time, 0.5, 0],
	[\delay_time, 0.55, 1.0], [\delay_fb, 0.45, 0.1], [\delay_tone, 0.5, 0.1], [\low_cut, 0.2, 0.1],
	[\rev_size, 0.85, 0.1], [\rev_damp, 0.5, 0.1]
] ++ 16.collect { |i| [("p" ++ (i + 1)).asSymbol, stepV.(palDegs[i]), 0] };
var def;

def = SynthDef(\bc_grain, { |out = 0, play = 0, freeze = 0, swell = 0, t_shuffle = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var pal, tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, rootS, period;
	var playEnv, st, sw, reseed, dens, glen, overlap, trig, hold, holdLen, sz, from, win, slot, v;
	var isRest, isTie, dd, cts, midi, oct, octN, gtrig, freq, dur, ratio, idx, pan, panC;
	var lastSlot, shp, gains, grains, sig, send, in, wet, verb, mix;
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
	period = Select.kr(sIdx, periods);
	rootS = root + (k[\transpose] * 24).round - 12;

	playEnv = Lag3UD.kr(play, *(k[\fade].linexp(0, 1, 0.5, 30, nil) * [0.5, 0.7])).squared;
	st = k[\swell_time].linexp(0, 1, 0.3, 15, nil);
	sw = Lag3UD.kr(swell, st * 0.5, st) * k[\swell_amt];

	// hold: reseed the synth's random generator at every loop -> the same grains again
	hold = freeze;
	holdLen = k[\hold_len].linexp(0, 1, 0.25, 8, nil);
	reseed = Trig1.kr(hold, 0.001) + (Impulse.kr(holdLen.reciprocal) * hold);
	RandSeed.kr(reseed, 1234 + PulseCount.kr(hold));

	// grain clock: DENSITY per second; JITTER replaces the regular pulse by random
	// (Poisson) grains. Both restart with the reseed, so a held loop repeats exactly.
	dens = k[\density].linexp(0, 1, 1, 80, nil) * (1 + (sw * 2));
	glen = k[\length].linexp(0, 1, 0.02, 1.5, nil) * (1 + sw);
	glen = glen.min(12 / dens);                                  // at most ~12 overlapping
	overlap = (dens * glen).max(1);
	trig = (Changed.kr(Sweep.kr(reseed, dens).floor) * (WhiteNoise.kr.range(0, 1) >= k[\jitter]))
		+ (WhiteNoise.kr.range(0, 1) < (dens * k[\jitter] * ControlDur.ir));
	trig = trig.clip(0, 1);

	// which slot: a window of SIZE slots from FROM, drifting; shuffle jumps it
	sz = (k[\size] * 15).round + 1;
	from = (k[\from] * 15).round;
	// (hold: Gate freezes the window; an LFNoise1 would still finish its current segment)
	win = Gate.kr(LFNoise1.kr(k[\drift_rate].linexp(0, 1, 0.005, 0.5, nil)) * k[\drift] * 8, 1 - hold)
		+ (TIRand.kr(0, 15, t_shuffle) * (PulseCount.kr(t_shuffle) > 0));
	slot = (from + win.round + TIRand.kr(0, sz - 1, trig)) % 16;
	v = Select.kr(slot, pal);
	isRest = v < restT;
	isTie = v > tieT;
	dd = v.madd(nnK, nnB).floor.clip(0, nnM1);                   // the screen's clamp
	cts = Select.kr(isFree, [BufRd.kr(1, tab, base + dd, 0, 1), v.madd(freeK, freeB)]);
	// TIE: the previous grain's pitch again
	midi = Latch.kr(cts.madd(0.01, rootS), trig * (1 - isRest) * (1 - isTie));
	octN = (k[\octaves] * 2).round;
	oct = TIRand.kr(octN.neg, octN, trig) * (TRand.kr(0, 1, trig) < k[\oct_chance].squared);
	midi = midi + (oct * period * 0.01) + (TRand.kr(-1, 1, trig) * k[\scatter].squared);
	gtrig = trig * (1 - isRest);
	lastSlot = Latch.kr(slot, gtrig);
	SendReply.kr(Changed.kr(Latch.kr(lastSlot, Impulse.kr(6))), '/step', lastSlot);

	freq = midi.midicps.clip(20, 12000);
	dur = glen * (2 ** TRand.kr(k[\len_rand].neg, k[\len_rand], trig));
	ratio = Select.kr(pick.(k[\fm_ratio], ratios.size), ratios);
	idx = k[\fm].squared * 6 * (1 + (TRand.kr(-1, 1, trig) * k[\fm_rand]));
	panC = (k[\pan_center] * 2 - 1) + (LFNoise2.kr(0.07) * k[\pan_motion]);
	pan = (panC + TRand.kr(k[\spread].neg, k[\spread], trig)).fold(-1, 1);

	// SHAPE: long Hann grains alone (soft) .. a short loud grain over a quiet long tail
	shp = k[\shape];
	gains = [(1 - (shp * 0.8)), shp * 1.6];
	grains = [
		GrainFM.ar(2, gtrig, dur, freq, freq * ratio, idx, pan, -1, 16),
		GrainSin.ar(2, gtrig * (shp > 0.01), (dur * 0.12).clip(0.006, 0.15), freq, pan, -1, 6)
	];
	sig = (grains[0] * gains[0]) + (grains[1] * gains[1]);
	// many overlapping grains add up roughly as sqrt(overlap)
	sig = sig * (overlap.sqrt.reciprocal * 0.5);
	sig = LPF.ar(sig, k[\tone].linexp(0, 1, 400, 18000, nil));

	// echo: ping-pong, then reverb; LOW_CUT high-passes the output
	send = sig * (k[\space] + (sw * 0.3)).min(1);
	in = LocalIn.ar(2);
	{
		var dt = k[\delay_time].linexp(0, 1, 0.05, 1.5, nil);
		wet = DelayL.ar(send + (in * k[\delay_fb] * 0.92), 1.6, [dt, dt * 1.33].clip(0.01, 1.6));
	}.value;
	wet = LPF.ar(wet, k[\delay_tone].linexp(0, 1, 800, 14000, nil));
	wet = wet.softclip;                                          // grains carry no DC
	LocalOut.ar(wet.reverse);
	mix = sig + wet;
	verb = FreeVerb2.ar(mix[0], mix[1], 1, k[\rev_size], k[\rev_damp]) * ((k[\reverb] + (sw * 0.3)).min(1) * 1.4);
	mix = HPF.ar(mix + verb, k[\low_cut].linexp(0, 1, 15, 300, nil));
	Out.ar(out, (mix * (k[\amp] * playEnv * 1.1)).tanh);     // the HPF also removes DC
});
("bc_grain: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

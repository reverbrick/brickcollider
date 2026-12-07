// bc_shepard: endless Shepard-Risset glissandi. A set of LAYERS sine tones, INTERVAL
// steps of the current tuning apart (the @tuning lines in bc_shepard.map; default JUST,
// 12 steps = the octave), all gliding together; each tone fades in at the bottom of a
// bell-shaped loudness curve and out at the top, then starts again at the bottom, so
// the sound rises (or falls) for ever. Original patch, core UGens only (scsynth 3.11).
//
// The glide walks through the tuning's own steps: STAIR 0 = a smooth glissando that
// passes every step at an even rate, towards 1 = a Shepard scale that jumps from step
// to step (FREE tuning: always smooth, 100 cent steps). In BP (Bohlen-Pierce) the
// period is the 3/1 tritave, so INTERVAL 13 = one tritave (INTERVAL goes up to 13).
// MAIN: SPEED (centre = still, right = rising, left = falling; up to 600 cents/s),
//   LAYERS 2..10, INTERVAL 1..13 steps between layers, CENTER = the pitch of the bell's
//   top (MIDI 30..90), BRIGHT = pure .. bright (a sine waveshaper
//   on the mix adds overtones; the tones stay pure sines), LAYER2 = level of a second
//   set a fixed interval above the first (L2_STEPS steps of the tuning counted from
//   the root, so in uneven tunings it can fall between steps) and DETUNE cents off
//   (beating, chords), WIDTH,
//   CUTOFF / RESONANCE (low-pass), REVERB, FADE.
// MOTION: random wobble of SPEED, CENTER, the filter and BRIGHT, each with its rate;
//   BELL (narrow .. wide loudness curve), TILT (the bell leans to the low or high end),
//   DRIFT (each tone wanders a few cents), RUSH_AMT / RUSH_TIME (button 4), STOP_TIME
//   (how long stop / reverse take to slow down and turn).
// SPACE: echo (SPACE = send, DELAY_TIME, DELAY_FB, DELAY_TONE), reverb room
//   (REV_SIZE, REV_DAMP), DRIVE (soft saturation), LOW_CUT.
// Buttons: 1 play (fades in / out over FADE), 2 reverse (the motion slows down and
//   turns round over STOP_TIME), 3 stop (the motion slows to a standstill; the chord
//   holds), 4 rush (hold): the glide speeds up by RUSH_AMT over RUSH_TIME.
// CPU: 20 sines (10 per set), one waveshaper, filter, echo and mono reverb; every pitch and
//   loudness is computed at control rate.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_shepard.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_shepard.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_shepard.map").split($\n)
	.select { |l| l.beginsWith("@") }
	.collect { |l| l.split($ ).reject(_.isEmpty) };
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
// one table row per tuning: the steps of ONE period plus the period itself at the end,
// so a linear BufRd glides from the last step into the next period; FREE = 12 x 100 cents
var rows = scales.collect { |sc| if(sc[0].isEmpty) { (0..12) * 100 } { sc[0] ++ [sc[1]] } };
var rowLen = rows.collect(_.size).maxItem;
var table = rows.collect { |r| r ++ (0 ! (rowLen - r.size)) }.flat;
var lens = rows.collect { |r| r.size - 1 };
var periods = scales.collect { |sc| if(sc[0].isEmpty) { 1200 } { sc[1] } };
var frees = scales.collect { |sc| if(sc[0].isEmpty) { 1 } { 0 } };
var justIdx = scales.detectIndex { |sc| sc[0].size == 12 and: { (sc[0][4] - 386.3).abs < 1 } } ? 0;
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
var intV = { |n, lo, hi| (n - lo) / (hi - lo) };              // value of a :lo..hi knob
var maxL = 10;
// knob controls: [name, default, lag]; lag 0 for steps and choices
var specs = [
	[\amp, 0.5, 0.1], [\tuning, (justIdx + 0.5) / scales.size, 0], [\speed, 0.62, 0.3], [\layers, intV.(8, 2, 10), 0],
	[\interval, intV.(12, 1, 13), 0], [\center, 0.5, 0.5], [\stair, 0, 0.1], [\bright, 0.2, 0.2],
	[\layer2, 0.35, 0.2], [\l2_steps, intV.(7, 0, 12), 0], [\detune, 0.15, 0.2], [\width, 0.7, 0.2],
	[\cutoff, 0.75, 0.2], [\resonance, 0.15, 0.1], [\reverb, 0.4, 0.1], [\fade, 0.4, 0],
	[\speed_mod, 0.15, 0.1], [\speed_rate, 0.3, 0.1], [\center_mod, 0.2, 0.1], [\center_rate, 0.3, 0.1],
	[\filt_mod, 0.2, 0.1], [\filt_rate, 0.3, 0.1], [\bright_mod, 0.2, 0.1], [\bright_rate, 0.3, 0.1],
	[\bell, 0.5, 0.2], [\tilt, 0.5, 0.2], [\drift, 0.2, 0.1], [\stop_time, 0.5, 0],
	[\rush_amt, 0.6, 0.1], [\rush_time, 0.5, 0],
	[\space, 0.25, 0.1], [\delay_time, 0.6, 1.0], [\delay_fb, 0.4, 0.1], [\delay_tone, 0.5, 0.1],
	[\rev_size, 0.85, 0.1], [\rev_damp, 0.5, 0.1], [\drive, 0.1, 0.1], [\low_cut, 0.15, 0.1]
];
var def;

def = SynthDef(\bc_shepard, { |out = 0, play = 0, reverse = 0, stop = 0, rush = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var tab, sIdx, len, period, isFree, base, nL, kSt, ivC, spanSt, spanC, playEnv, stT;
	var sb, rate, dir, rushK, ph, stair, cMidi, lowMidi, skew, bellP, brightK, drift, drifts;
	var l2n, l2lvl, det, decode, r2, tones, norm, even, odd, w, sig, send, in, wet, verb, mix, cut;
	specs.do { |s, i| k[s[0]] = kv[i] };

	tab = LocalBuf.newFrom(table);
	sIdx = pick.(k[\tuning], scales.size);
	len = Select.kr(sIdx, lens);
	period = Select.kr(sIdx, periods);
	isFree = Select.kr(sIdx, frees);
	base = sIdx * rowLen;
	nL = (k[\layers] * 8).round + 2;                             // 2..10 layers
	kSt = (k[\interval] * 12).round + 1;                         // 1..13 steps per layer
	// cents of a position counted in steps (fractions glide linearly to the next step)
	decode = { |pos| (period * (pos / len).floor) + BufRd.kr(1, tab, base + (pos % len), 0, 2) };
	ivC = decode.(kSt);
	spanSt = nL * kSt;                                           // steps over all the layers
	spanC = nL * ivC;

	playEnv = Lag3UD.kr(play, *(k[\fade].linexp(0, 1, 0.5, 30, nil) * [0.5, 0.7])).squared;

	// motion: cents per second, turned round by reverse, slowed to nothing by stop
	stT = k[\stop_time].linexp(0, 1, 0.2, 20, nil);
	sb = k[\speed] * 2 - 1;
	rate = sb.sign * sb.squared * 600;
	rate = rate * (2 ** (LFNoise2.kr(k[\speed_rate].linexp(0, 1, 0.01, 1, nil)) * k[\speed_mod] * 1.5));
	dir = Lag2.kr(1 - (reverse * 2), stT);
	rushK = Lag2.kr(rush, k[\rush_time].linexp(0, 1, 0.2, 20, nil)) * k[\rush_amt] * 7 + 1;
	rate = rate * dir * rushK * Lag2.kr(1 - stop, stT);
	// one phase for the whole set, 0..1 = one layer's trip from bottom to top
	ph = Phasor.kr(0, (rate / spanC.max(1)) * ControlDur.ir, 0, 1);

	stair = k[\stair].min(0.97) * (1 - isFree);
	cMidi = k[\center].linlin(0, 1, 30, 90, nil)
		+ (LFNoise2.kr(k[\center_rate].linexp(0, 1, 0.01, 1, nil)) * k[\center_mod] * 18);
	lowMidi = cMidi - (spanC * 0.005);
	skew = 2 ** ((k[\tilt] * 2 - 1) * 1.5);
	bellP = k[\bell].linexp(0, 1, 4, 0.6, nil);
	brightK = (k[\bright] + (LFNoise2.kr(k[\bright_rate].linexp(0, 1, 0.01, 1, nil)) * k[\bright_mod] * 0.5)).clip(0, 1);
	drift = k[\drift] * 0.2;                                     // semitones
	drifts = 3.collect { |j| LFNoise2.kr(0.05 + (j * 0.031)) };   // shared by every third tone
	l2n = (k[\l2_steps] * 12).round;
	l2lvl = k[\layer2].squared;
	det = k[\detune].squared * 0.5;                              // up to 50 cents

	// 10 tones; set 2 = the same tones L2_STEPS (counted from the root: a fixed
	// interval) higher and DETUNE cents off, at LAYER2's level
	r2 = 2 ** ((decode.(l2n) + (det * 100)) / 1200);
	tones = maxL.collect { |i|
		var x = (ph + (i / nL)).wrap(0, 1);
		var pos = x * spanSt;
		var fl = pos.floor, fr = pos - fl;
		var q = fl + ((fr - stair) / (1 - stair)).clip(0, 1);
		var midi = lowMidi + (decode.(q) * 0.01) + (drifts[i % 3] * drift);
		var freq = midi.midicps.clip(8, 16000);
		// bell-shaped loudness over the trip: zero at both ends, so the jump is silent
		var a = ((x ** skew) * pi).sin.max(0) ** bellP * (i < nL).lag(0.05);
		[SinOsc.ar(freq, 0, a), SinOsc.ar((freq * r2).min(16000), 0, a * l2lvl), a]
	};
	norm = (tones.collect { |t| t[2].squared }.sum * (1 + l2lvl.squared)).max(0.05).sqrt.reciprocal.lag(0.2) * 0.22;
	// even tones lean left, odd tones right (set 2 the other way round)
	even = tones.select { |t, i| i.even }.collect { |t| t[0] } ++ tones.select { |t, i| i.odd }.collect { |t| t[1] };
	odd = tones.select { |t, i| i.odd }.collect { |t| t[0] } ++ tones.select { |t, i| i.even }.collect { |t| t[1] };
	even = even.sum; odd = odd.sum;
	w = k[\width] * 0.5;
	sig = [(even * (0.5 + w)) + (odd * (0.5 - w)), (odd * (0.5 + w)) + (even * (0.5 - w))];
	sig = sig * norm;
	// BRIGHT: sin() waveshaping (phase-modulation-like overtones), level-matched
	sig = sig + ((((sig * brightK.linexp(0, 1, 3, 12, nil)).sin * 0.3) - sig) * brightK);
	sig = (sig * k[\drive].linexp(0, 1, 1, 8, nil)).distort * k[\drive].linexp(0, 1, 1.2, 0.45, nil);   // x / (1 + |x|), cheaper than tanh
	cut = k[\cutoff].linexp(0, 1, 80, 16000, nil)
		* (2 ** (LFNoise2.kr(k[\filt_rate].linexp(0, 1, 0.01, 1, nil)) * k[\filt_mod] * 2));
	sig = RLPF.ar(sig, cut.clip(30, 18000), k[\resonance].linlin(0, 1, 1.0, 0.1, nil), k[\resonance].linlin(0, 1, 1, 0.5, nil));

	// echo, then reverb
	send = sig * k[\space];
	in = LocalIn.ar(2);
	{
		var dt = k[\delay_time].linexp(0, 1, 0.05, 1.5, nil);
		wet = DelayL.ar(send + (in * k[\delay_fb] * 0.92), 1.6, [dt, dt * 1.25].clip(0.01, 1.6));
	}.value;
	wet = LPF.ar(wet, k[\delay_tone].linexp(0, 1, 800, 14000, nil)).softclip;   // the tones carry no DC
	LocalOut.ar(wet.reverse);
	mix = sig + wet;
	// reverb: one mono FreeVerb (half the cost of FreeVerb2), widened by an all-pass on the right
	verb = FreeVerb.ar(mix.sum * 0.5, 1, k[\rev_size], k[\rev_damp]);
	verb = [verb, AllpassN.ar(verb, 0.05, 0.0213, 0.6)] * (k[\reverb] * 1.6);
	mix = mix + verb;
	// LOW_CUT: a gentle one-pole high-pass (it also removes DC)
	mix = mix - OnePole.ar(mix, (-2pi * k[\low_cut].linexp(0, 1, 15, 300, nil) * SampleDur.ir).exp);
	Out.ar(out, (mix * (k[\amp] * playEnv * 1.2)).tanh);
});
("bc_shepard: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

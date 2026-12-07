// bc_pad: a slow, lush chord pad that moves through a progression of up to 8 chords,
// each built from a palette of 16 pitches in the current tuning (the @tuning lines in
// bc_pad.map; default JUST, a C minor scale from C3). Original patch, core UGens only
// (runs on scsynth 3.11).
//
// Chords: c1..c8 (CHORDS page) each name a palette slot, the chord's root, like the
//   sequence steps of bc_perf; PROG_LEN of them play in turn, one every CHANGE seconds.
//   A chord stacks SIZE tones (1..6) SPREAD palette slots apart (2 = thirds in a scale
//   palette: slot 1 = C Eb G Bb), always upwards (a tone that would fall below the one
//   under it moves up a period), then VOICING moves some of them by periods: CLOSE,
//   OPEN (every second tone up), DROP (the root down), WIDE (the root down, the upper
//   tones up). TONE1..TONE6 = the chance that each tone sounds, drawn anew at each
//   chord. A chord step at REST = silence for that chord, TIE = the previous chord
//   holds on; a REST palette slot mutes the tone. The screen frames the chord's root
//   (palette) and the chord step that is playing.
// Voices: two banks of six saws, alternately left and right and detuned up and down
//   by DETUNE (the chorus thickens them further), so
//   a new chord fades in (ATTACK) on one bank while the old one fades out (RELEASE) on
//   the other. A sine SUB plays the root a period down. Shared: low-pass (CUTOFF /
//   RESONANCE) moved by a slow random FILT_MOD at FILT_RATE and opened by FILT_SWELL
//   at every chord change, an ensemble chorus (CHORUS, CHORUS_RATE, CHORUS_DEPTH),
//   DRIFT (each voice wanders a few cents), DRIVE, reverb, LOW_CUT.
// Buttons: 1 play (fades in / out over FADE), 2 hold (the current chord stays; the
//   progression waits), 3 next (go to the next chord now, also while held), 4 jump
//   (go to a random other chord of the progression).
// CPU: 12 saws + 2 sines, one filter, one chorus and one mono reverb; everything else at
//   control rate.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_pad.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_pad.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_pad.map").split($\n)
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
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
var intV = { |n, lo, hi| (n - lo) / (hi - lo) };              // value of a :lo..hi knob
// default palette: JUST C minor (aeolian) from C3, two octaves and a step
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
var palDegs = [0, 2, 3, 5, 7, 8, 10, 12, 14, 15, 17, 19, 20, 22, 24, 26];
// default progression, roots as palette slots (0-based): Cm7 Fm7 Bb7 Ebmaj7 Abmaj7
// Dm7b5 Gm7 Cm7, around the circle of fifths
var slotV = { |i| restT + ((i + 0.5) / 16 * (tieT - restT)) };
var chordSlots = [0, 3, 6, 2, 5, 1, 4, 0];
var voicings = [[0, 0, 0, 0, 0, 0], [0, 1, 0, 1, 0, 1], [-1, 0, 0, 0, 0, 0], [-1, 0, 1, 0, 1, 1]];
var toneProb = [1, 0.95, 0.9, 0.75, 0.5, 0.35];
var nV = 6;
// knob controls: [name, default, lag]; lag 0 for steps and choices
var specs = [
	[\amp, 0.5, 0.1], [\tuning, (justIdx + 0.5) / scales.size, 0], [\change, 0.5, 0], [\prog_len, intV.(8, 1, 8), 0],
	[\size, intV.(4, 1, 6), 0], [\spread, intV.(2, 1, 4), 0], [\voicing, 1.5 / 4, 0], [\detune, 0.3, 0.2],
	[\attack, 0.55, 0], [\release, 0.6, 0], [\cutoff, 0.45, 0.3], [\resonance, 0.15, 0.1],
	[\chorus, 0.5, 0.1], [\sub, 0.25, 0.2], [\reverb, 0.45, 0.1], [\fade, 0.4, 0],
	[\transpose, 0.5, 0], [\glide, 0.2, 0],
	[\filt_mod, 0.3, 0.1], [\filt_rate, 0.3, 0.1], [\filt_swell, 0.3, 0.1], [\width, 0.8, 0.2],
	[\drift, 0.3, 0.1], [\drift_rate, 0.3, 0.1], [\chorus_rate, 0.35, 0.1], [\chorus_depth, 0.5, 0.1],
	[\rev_size, 0.85, 0.1], [\rev_damp, 0.5, 0.1], [\drive, 0.15, 0.1], [\low_cut, 0.25, 0.1]
] ++ 6.collect { |j| [("tone" ++ (j + 1)).asSymbol, toneProb[j], 0] }
++ 8.collect { |i| [("c" ++ (i + 1)).asSymbol, slotV.(chordSlots[i]), 0] }
++ 16.collect { |i| [("p" ++ (i + 1)).asSymbol, stepV.(palDegs[i]), 0] };
var def;

def = SynthDef(\bc_pad, { |out = 0, play = 0, hold = 0, t_next = 0, t_jump = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var pal, cs, tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, period, rootS;
	var decode, playEnv, chT, plen, timer, adv, total, cidx, cv, cRest, cTie, change, rootSlot;
	var bank, size, sp, vc, att, rel, gl, drift, drR, det, bankSig, subs, sig, cut, swellEnv;
	var w, ch, verb;
	specs.do { |s, i| k[s[0]] = kv[i] };
	pal = 16.collect { |i| k[("p" ++ (i + 1)).asSymbol] };
	cs = 8.collect { |i| k[("c" ++ (i + 1)).asSymbol] };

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
	period = Select.kr(sIdx, periods) * 0.01;                   // in semitones
	rootS = root + (k[\transpose] * 24).round - 12;
	decode = { |v|                                               // -> midi note
		var dd = v.madd(nnK, nnB).floor.clip(0, nnM1);           // the screen's clamp
		Select.kr(isFree, [BufRd.kr(1, tab, base + dd, 0, 1), v.madd(freeK, freeB)]).madd(0.01, rootS)
	};

	playEnv = Lag3UD.kr(play, *(k[\fade].linexp(0, 1, 0.5, 30, nil) * [0.5, 0.7])).squared;

	// progression: a chord every CHANGE seconds (waits while held), next / jump buttons
	chT = k[\change].linexp(0, 1, 2, 60, nil);
	plen = (k[\prog_len] * 7).round + 1;
	timer = Changed.kr(Sweep.kr(t_next + t_jump, chT.reciprocal * (1 - hold)).floor) * (1 - hold);
	adv = (timer + t_next + t_jump).clip(0, 1);
	total = PulseCount.kr(adv) + Integrator.kr(t_jump * TIRand.kr(0, (plen - 2).max(0), t_jump));   // jump: 1..PROG_LEN-1 on
	cidx = total % plen;
	cv = Select.kr(cidx, cs);
	cRest = cv < restT;
	cTie = cv > tieT;
	change = adv * (1 - cTie);                                   // TIE: the old chord holds
	rootSlot = Gate.kr(pick.((cv - restT) / (tieT - restT), 16), (1 - cRest) * (1 - cTie));
	SendReply.kr((change + Impulse.kr(0)) * (1 - cRest), '/step', rootSlot);
	SendReply.kr(adv + Impulse.kr(0), '/seq', cidx);

	bank = PulseCount.kr(change) % 2;
	size = (k[\size] * 5).round + 1;
	sp = (k[\spread] * 3).round + 1;
	vc = pick.(k[\voicing], voicings.size);
	att = k[\attack].linexp(0, 1, 0.1, 20, nil);
	rel = k[\release].linexp(0, 1, 0.2, 30, nil);
	gl = k[\glide].linexp(0, 1, 0.01, 5, nil);
	drift = k[\drift] * 0.15;
	drR = k[\drift_rate].linexp(0, 1, 0.02, 1, nil);
	det = k[\detune].squared * 0.012 + 0.0005;
	swellEnv = Decay2.kr(change, att * 0.6, rel) * k[\filt_swell];

	// two banks: the active one follows the current chord, the other holds and fades
	subs = 0;
	bankSig = [0, 1].collect { |b|
		var act = (bank - b).abs < 0.5;
		var on = act * (1 - cRest);
		var prev = 0, out = [0, 0];
		nV.do { |j|
			var slot = (rootSlot + (j * sp)) % 16;
			var v = Select.kr(slot, pal);
			var ok = (v >= restT) * (v <= tieT);
			var m = decode.(v);
			var chance = TRand.kr(0, 1, change * act) < k[("tone" ++ (j + 1)).asSymbol];
			var target, a, f, lvl, side;
			if(j > 0) { m = m + (((prev - m) / period).ceil.max(0) * period) };   // stack upwards
			prev = m;
			m = m + (Select.kr(vc, voicings.collect(_[j])) * period);
			m = Gate.kr(m, act).lag(gl);
			target = on * ok * (j < size) * chance;
			a = Lag3UD.kr(target, att, rel);
			f = (m + (LFNoise2.kr(drR * (1 + (j * 0.17) + (b * 0.11))) * drift)).midicps;
			lvl = a * if(j > 0) { 0.85 } { 1 };
			side = (j + b) % 2;                                    // alternately left / right
			out[side] = out[side] + (Saw.ar(f * (1 + (det * (side * 2 - 1)))) * lvl);
			if(j == 0) {
				subs = subs + (SinOsc.ar(f * (2 ** (period.neg / 12))) * a);
			};
		};
		out
	};
	sig = (bankSig[0] + bankSig[1]) * 0.09;
	sig = sig + (subs * k[\sub].squared * 0.35);
	// width: every voice sits on one side; WIDTH folds them towards the middle
	w = k[\width] * 0.5 + 0.5;
	sig = [(sig[0] * w) + (sig[1] * (1 - w)), (sig[1] * w) + (sig[0] * (1 - w))];
	sig = (sig * k[\drive].linexp(0, 1, 1, 6, nil)).distort * k[\drive].linexp(0, 1, 1.3, 0.5, nil);
	cut = k[\cutoff].linexp(0, 1, 120, 14000, nil)
		* (2 ** ((LFNoise2.kr(k[\filt_rate].linexp(0, 1, 0.005, 0.5, nil)) * k[\filt_mod] * 1.5) + (swellEnv * 2.5)));
	sig = RLPF.ar(sig, cut.clip(40, 18000), k[\resonance].linlin(0, 1, 1.0, 0.12, nil), k[\resonance].linlin(0, 1, 1, 0.6, nil));

	// ensemble: one modulated short delay per side, opposite phases, mixed with the dry
	ch = {
		var r = k[\chorus_rate].linexp(0, 1, 0.05, 2, nil);
		var dpt = k[\chorus_depth] * 0.006;
		var lfo = SinOsc.kr(r * [1, 1.13], [0, pi]) + (LFNoise2.kr(r * 0.7 ! 2) * 0.3);
		DelayL.ar(sig.reverse, 0.03, (lfo * dpt * 0.5) + (dpt * 0.6) + 0.008)
	}.value;
	sig = sig + ((ch - sig) * k[\chorus] * 0.5);

	// reverb: one mono FreeVerb (half the cost of FreeVerb2), widened by an all-pass on the right
	verb = FreeVerb.ar(sig.sum * 0.5, 1, k[\rev_size], k[\rev_damp]);
	verb = [verb, AllpassN.ar(verb, 0.05, 0.0213, 0.6)] * (k[\reverb] * 1.6);
	sig = sig + verb;
	// LOW_CUT: a gentle one-pole high-pass (it also removes DC)
	sig = sig - OnePole.ar(sig, (-2pi * k[\low_cut].linexp(0, 1, 15, 300, nil) * SampleDur.ir).exp);
	Out.ar(out, (sig * (k[\amp] * playEnv * 3.6)).tanh);
});
("bc_pad: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

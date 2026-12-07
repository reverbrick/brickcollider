// bc_drone: a deep, slowly evolving drone of eight voices, tuned by the same tuning
// tables as bc_perf (the @tuning lines in bc_drone.map; default JUST, root C2).
// Original patch, core UGens only (runs on scsynth 3.11).
//
// Each voice: two VarSaw oscillators (the second BEAT Hz above the first) through a
//   one-voice low-pass; WAVE goes from a soft triangle to a bright saw. Each voice
//   breathes on its own slow random LFO (RATE): BREATH sets how much its level moves,
//   GLOW how much its brightness follows. DRIFT bends its pitch a few cents.
// PITCH: v1..v8 as steps of the tuning over three periods from @root. Far left = REST
//   (the voice fades out), far right = TIE (the voice holds the pitch it had).
// Shared: DRIVE (tanh) and a resonant low-pass (CUTOFF / RESONANCE, moved by FILT_MOD
//   at FILT_RATE), a sine SUB an octave under voice 1, a NOISE layer (band-passed pink
//   noise, NOISE_COLOR / NOISE_Q, drifting by NOISE_MOD at NOISE_RATE).
// BODY: four resonant modes (Resonz) tuned to BODY_PITCH, ratios by BODY_SHAPE
//   (HARM 1 2 3 4, ODD 1 3 5 7, BELL, FIFTH 1 1.5 2 3), fed by the voices and/or the
//   noise (BODY_FEED); BODY_DECAY = ring time, BODY_WIDTH detunes the right channel.
// SPACE: ping-pong delay (0.08..2.8 s) whose feedback passes a pitch shifter (SHIMMER,
//   SHIM_INT up an octave / fifth / fourth / two octaves) and a tone filter; then a
//   FreeVerb2 room (REV_SIZE, REV_DAMP); LOW_CUT high-passes the output.
// Buttons: 1 play (fades in / out over FADE, 0.5..30 s), 2 freeze (the delay loop
//   holds what it has, input closed), 3 shift: STEP = every voice jumps to a random
//   step within +-JUMP of its knob (JUMP 0 = back to the knobs; FREE ignores it), MOVE =
//   the voice levels are scattered anew (SCATTER), BOTH; AUTO shifts by itself.
//   4 swell (hold): over SWELL_TIME everything opens (filter, brightness, breath
//   stops, more space and reverb), by SWELL_AMT; it sinks back when released.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_drone.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_drone.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_drone.map").split($\n)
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
// one table row per tuning: the cents of every step over all the periods (FREE: none),
// so a voice decodes its step with one BufRd
var rows = scales.collect { |sc| var l = sc[0].size; (l * octaves).collect { |d| (sc[1] * (d div: l)) + sc[0][d % l] } };
var rowLen = rows.collect(_.size).maxItem.max(1);
var table = rows.collect { |r| r ++ (0 ! (rowLen - r.size)) }.flat;
var lens = rows.collect(_.size);
var justIdx = scales.detectIndex { |sc| sc[0].size == 12 and: { (sc[0][4] - 386.3).abs < 1 } } ? 0;
// a knob that picks one of n choices: the same arithmetic as the screen
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
// default chord, JUST steps from C2: C2 G2 C3 G3 C4 E3 Bb3(9/5) D4(9/8)
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
var vDegs = [0, 7, 12, 19, 24, 16, 22, 26];
var vLevel = [0.85, 0.7, 0.7, 0.55, 0.45, 0.5, 0.4, 0.35];
var vPan = [-0.1, 0.1, -0.4, 0.4, -0.7, 0.7, -0.25, 0.25].collect { |p| p * 0.5 + 0.5 };
var vBeat = [0.15, 0.2, 0.22, 0.25, 0.25, 0.28, 0.3, 0.32];
var vWave = [0.3, 0.35, 0.4, 0.45, 0.3, 0.5, 0.4, 0.3];
var vRate = [0.25, 0.35, 0.3, 0.45, 0.4, 0.5, 0.55, 0.6];
var panSign = [1, -1, 0.7, -0.7, 0.5, -0.5, -0.85, 0.85];
// knob controls: [name, default, lag]; lag 0 for steps and choices (a lag would sweep
// through the steps in between). All of them become one LagControl in the def.
var specs = [
	[\amp, 0.5, 0.1], [\tuning, (justIdx + 0.5) / scales.size, 0], [\transpose, 0.5, 0], [\width, 0.8, 0.2],
	[\cutoff, 0.55, 0.3], [\resonance, 0.2, 0.1], [\drive, 0.2, 0.1], [\sub, 0.3, 0.2],
	[\noise, 0.15, 0.2], [\body, 0.3, 0.2], [\space, 0.35, 0.2], [\reverb, 0.35, 0.2],
	[\fade, 0.45, 0], [\glide, 0.5, 0], [\shift_mode, 0.5, 0], [\jump, 0.29, 0],
	[\breath, 0.5, 0.1], [\glow, 0.4, 0.1], [\drift, 0.3, 0.1], [\drift_rate, 0.3, 0.1],
	[\filt_mod, 0.3, 0.1], [\filt_rate, 0.3, 0.1], [\pan_mod, 0.3, 0.1], [\pan_rate, 0.3, 0.1],
	[\speed, 0.5, 0.1], [\auto, 0, 0], [\scatter, 0.5, 0.1], [\swell_amt, 0.7, 0.1],
	[\swell_time, 0.5, 0],
	[\body_pitch, stepV.(12), 0], [\body_shape, 0, 0], [\body_decay, 0.5, 0.2], [\body_bright, 0.4, 0.2],
	[\body_feed, 0.3, 0.1], [\body_width, 0.3, 0.1],
	[\noise_color, 0.45, 0.3], [\noise_q, 0.4, 0.1], [\noise_mod, 0.5, 0.1], [\noise_rate, 0.3, 0.1],
	[\delay_time, 0.6, 1.0], [\delay_fb, 0.6, 0.1], [\delay_tone, 0.5, 0.1], [\delay_mod, 0.3, 0.1],
	[\shimmer, 0.25, 0.1], [\shim_int, 0, 0], [\rev_size, 0.85, 0.1], [\rev_damp, 0.5, 0.1],
	[\low_cut, 0.2, 0.1]
] ++ 8.collect { |i| var n = i + 1; [
	["v%_pitch".format(n).asSymbol, stepV.(vDegs[i]), 0],
	["v%_level".format(n).asSymbol, vLevel[i], 0.2], ["v%_pan".format(n).asSymbol, vPan[i], 0.2],
	["v%_beat".format(n).asSymbol, vBeat[i], 0.2], ["v%_wave".format(n).asSymbol, vWave[i], 0.2],
	["v%_rate".format(n).asSymbol, vRate[i], 0.2]
] }.flatten(1);
var def;

def = SynthDef(\bc_drone, { |out = 0, play = 0, freeze = 0, swell = 0, t_shift = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, rootS, decode;
	var playEnv, st, sw, spd, mode, autoT, shiftT, stepT, moveT, stepOn, j, jneg, gl;
	var driftHz, driftAmt, breathK, breathC, glowK, wOff, scatM, panLfoW, w2, wneg, rateK;
	var voices = 0, f1, filt, nz, bodyIn, bodySig, send, in, loop, wet, shim, mix, verb, sig;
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
	decode = { |v, off|                                       // -> midi note
		var dd = (v.madd(nnK, nnB).floor + off).clip(0, nnM1);   // the screen's clamp
		var c = Select.kr(isFree, [BufRd.kr(1, tab, base + dd, 0, 1), v.madd(freeK, freeB)]);
		c.madd(0.01, rootS)
	};

	// play fades the whole drone; swell rises and sinks slowly
	playEnv = Lag3UD.kr(play, *(k[\fade].linexp(0, 1, 0.5, 30, nil) * [0.5, 0.7])).squared;
	st = k[\swell_time].linexp(0, 1, 0.3, 15, nil);
	sw = Lag3UD.kr(swell, st * 0.5, st) * k[\swell_amt];
	spd = k[\speed].linexp(0, 1, 0.25, 4, nil);

	// shift: button 3 or AUTO; STEP moves pitches, MOVE scatters the voice levels
	mode = pick.(k[\shift_mode], 3);
	autoT = Impulse.kr(Select.kr(pick.(k[\auto], 6), [0, 1/300, 1/120, 1/60, 1/30, 1/15])) * (k[\auto] >= (1/6));
	shiftT = t_shift + autoT;
	stepT = shiftT * (mode.absdif(1) > 0);
	moveT = shiftT * (mode > 0);
	stepOn = PulseCount.kr(stepT) > 0;
	j = (k[\jump] * 7).round;
	jneg = j.neg;
	gl = k[\glide].linexp(0, 1, 0.05, 20, nil);

	// shared voice scaling
	driftHz = k[\drift_rate].linexp(0, 1, 0.01, 1, nil) * spd;
	driftAmt = k[\drift] * 0.25;                               // up to +-25 cents
	breathK = k[\breath] * (1 - sw) * 0.5;
	breathC = 1 - breathK;
	glowK = k[\glow] * 0.4;
	wOff = sw * 0.3;
	scatM = (k[\scatter] * (PulseCount.kr(moveT) > 0)).neg;
	rateK = spd * 0.003;
	w2 = k[\width] * 2;
	wneg = k[\width].neg;
	panLfoW = LFNoise2.kr(k[\pan_rate].linexp(0, 1, 0.005, 0.3, nil) * spd) * k[\pan_mod] * k[\width];

	8.do { |i|
		var n = i + 1, vk = { |name| k["v%_%".format(n, name).asSymbol] };
		var vp = vk.(\pitch), wave = vk.(\wave);
		var off = TIRand.kr(jneg, j, stepT) * stepOn;
		var midi = LFNoise2.kr(driftHz).madd(driftAmt, decode.(vp, off));
		// TIE: hold the last pitch; REST: fade the voice out
		var freq = Gate.kr(midi, vp <= tieT).lag(gl).midicps;
		// slow breathing: one random LFO per voice moves its level and brightness
		var lfo = LFNoise2.kr(vk.(\rate).linexp(0, 1, 1, 166, nil) * rateK);   // 0.003..0.5 Hz
		var scatA = TRand.kr(0, 1, moveT).madd(scatM, 1);          // MOVE: a new level per shift
		var vAmp = (vk.(\level) * (vp >= restT) * scatA * lfo.madd(breathK, breathC)).lag(3);
		var w = lfo.madd(glowK, wave) + wOff;
		var osc = VarSaw.ar([freq, vk.(\beat).squared.madd(4, freq)], 0, w.madd(-0.47, 0.5)).sum;
		var v = LPF.ar(osc, (freq * w.linexp(0, 1, 1.2, 40, nil)).min(16000)) * vAmp;
		if(i == 0) { f1 = freq };
		voices = voices + Pan2.ar(v, panLfoW.madd(panSign[i], vk.(\pan).madd(w2, wneg)));
	};
	voices = voices * 0.14;

	// shared drive + resonant low-pass, then the sub underneath
	filt = (voices * k[\drive].linexp(0, 1, 1, 12, nil)).tanh * k[\drive].linexp(0, 1, 1, 0.35, nil);
	filt = RLPF.ar(filt,
		(k[\cutoff].linexp(0, 1, 60, 14000, nil)
			* (2 ** (LFNoise2.kr(k[\filt_rate].linexp(0, 1, 0.005, 0.5, nil) * spd) * k[\filt_mod] * 2))
			* (1 + (sw * 4))).clip(30, 18000),
		k[\resonance].linlin(0, 1, 1.0, 0.07, nil));
	filt = filt + (SinOsc.ar(f1 * 0.5) * k[\sub].squared * 0.25);

	// noise layer: band-passed pink noise, its band drifting
	nz = BPF.ar(PinkNoise.ar ! 2,
		(k[\noise_color].linexp(0, 1, 120, 9000, nil)
			* (2 ** (LFNoise2.kr(k[\noise_rate].linexp(0, 1, 0.005, 0.5, nil) * spd) * k[\noise_mod] * 1.5))).clip(40, 16000),
		k[\noise_q].linexp(0, 1, 2.0, 0.03, nil),
		k[\noise_q].linexp(0, 1, 1.0, 4.0, nil));                    // narrow bands keep their level

	// body: four resonant modes on BODY_PITCH; Resonz, bandwidth from the ring time
	bodyIn = (voices.sum * (1 - k[\body_feed])) + (nz.sum * k[\body_feed] * 0.3);
	bodySig = {
		var bf = decode.(k[\body_pitch], 0).lag(0.5).midicps;
		var shp = pick.(k[\body_shape], 4);
		var ratios = [[1, 2, 3, 4], [1, 3, 5, 7], [1, 2.76, 5.40, 8.93], [1, 1.5, 2, 3]].flop.collect { |r| Select.kr(shp, r) };
		var t60 = k[\body_decay].linexp(0, 1, 0.3, 10, nil);
		var a = k[\body_bright].linexp(0, 1, 0.15, 1, nil), a2 = a * a;
		var fs = ratios * bf;
		var rq = ((2.2 / t60) / fs).clip(0.0005, 0.5);
		// narrow modes pass less energy: make up roughly 1 / sqrt(rq) of the fundamental
		var g = ((bf * t60 / 2.2).sqrt.min(30) * 0.12) * [1, a, a2, a2 * a];
		[fs, fs * (1 + (k[\body_width] * 0.02))].collect { |f| Resonz.ar(bodyIn, f, rq, g).sum }
	}.value;
	bodySig = (bodySig * (1 + sw)).tanh * k[\body];

	mix = filt + (nz * k[\noise].squared * 0.6) + bodySig;

	// delay: ping-pong, feedback through shimmer (pitch shift) and tone; freeze holds it
	send = mix * (k[\space] + (sw * 0.3)).min(1);
	in = LocalIn.ar(2);
	shim = PitchShift.ar(in, 0.2, Select.kr(pick.(k[\shim_int], 4), [2, 1.5, 4/3, 4]), 0.005, 0.02);
	loop = in + ((shim - in) * k[\shimmer]);
	loop = LPF.ar(HPF.ar(loop, 60), k[\delay_tone].linexp(0, 1, 600, 14000, nil));
	{
		var fz = freeze.lag(0.1);
		var fb = k[\delay_fb] * 0.95;
		var dt = k[\delay_time].linexp(0, 1, 0.08, 2.8, nil);
		var dm = k[\delay_mod] * 0.02;
		var dts = [dt, dt * 1.07].collect { |d, i| (d * LFNoise2.kr(0.1 + (i * 0.03)).madd(dm, 1)).clip(0.01, 2.95) };
		wet = DelayC.ar(((send + (loop * fb)) * (1 - fz)) + (in * 0.999 * fz), 3, dts);
	}.value;
	wet = LeakDC.ar(wet).tanh;
	LocalOut.ar(wet.reverse);

	mix = mix + (wet * (k[\space] + (freeze * 0.5)).min(1));
	// the reverb hears no deep fundamentals: sustained low tones came back out of phase
	// on one side and unbalanced the stereo image (and muddied it)
	verb = HPF.ar(mix, 160);
	verb = FreeVerb2.ar(verb[0], verb[1], 1, k[\rev_size], k[\rev_damp]) * ((k[\reverb] + (sw * 0.3)).min(1) * 1.5);
	sig = HPF.ar(mix + verb, k[\low_cut].linexp(0, 1, 15, 300, nil));
	Out.ar(out, (LeakDC.ar(sig) * (k[\amp] * playEnv * (1 + (sw * 0.3)))).tanh);
});
("bc_drone: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

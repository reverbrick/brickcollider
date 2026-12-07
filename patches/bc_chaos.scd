// bc_chaos: a voice played by chaotic systems. Chaotic maps are both the sound and the
// hands that play it: a slow Lorenz attractor bends the pitch (snapped to the current
// tuning, the @tuning lines in bc_chaos.map; default JUST, root C2), a second one moves
// the filter and the timbre, and a Henon map, read on every clock step, decides which
// steps strike. Original patch, core UGens only (runs on scsynth 3.11).
//
// Sound: a pitched SinOscFB (TIMBRE = its feedback) mixed (MIX) with a chaotic map run
//   as an oscillator: SOURCE HENON (HenonC), LATOO (LatoocarfianC), FBSINE (FBSineC),
//   STAND (StandardL), CUSP (CuspL), iterated ITER times per period of the pitch; CHAOS
//   moves its parameter from nearly periodic (a buzzing tone) to fully chaotic (noise).
//   XMOD lets the map frequency-modulate the sine; SUB adds a sine an octave down.
//   Then DRIVE (tanh) and a resonant low-pass (CUTOFF, RESONANCE); the voice is mono,
//   the ping-pong echo and the room make the stereo.
// Pitch: CENTER is a step of the tuning (REST = silent, TIE = the pitch stops moving);
//   the Lorenz x (MOD_RATE, MOD_CHAOS = its r: low settles into one wing, high is
//   wild) moves it up to RANGE steps either way. QUANT snaps it to the steps (0 =
//   glissando), SMOOTH glides, HOLD FREE = the pitch moves all the time, HIT = it is
//   sampled at each strike.
// Rhythm: on every DIV 16ths of the clock (TEMPO) the Henon map is read (RHY_RATE =
//   how fast it runs against the clock, RHY_CHAOS its a); LEVEL strikes when it is above
//   the DENSITY threshold, CROSS when it crossed the threshold since the last step.
//   A strike pings the envelope (ATTACK, DECAY); GATE_AMT 0 = no envelope (a drone),
//   1 = only the strikes sound. ACCENT = the map's value sets the strike's loudness,
//   ENV_FILT = how far a strike opens the filter.
// Modulation: FILT_MOD and TIMB_MOD = the second Lorenz on the cutoff and the timbre.
// Buttons: 1 play (fades over FADE), 2 freeze (the echo holds its loop), 3 kick (a
//   strike now, and the attractors are pushed: the pitch jumps), 4 calm (hold: the
//   systems settle: chaos and modulation sink to the minimum while held).
// MIDI: /note per strike, /clk on each 16th. EXT clock: t_clk from bcknobs.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_chaos.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_chaos.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_chaos.map").split($\n)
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
var choice = { |i, n| (i + 0.5) / n };
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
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
	[\amp, 0.5, 0.1], [\tuning, choice.(justIdx, scales.size), 0], [\center, stepV.(12), 0], [\range, 0.5, 0],
	[\source, choice.(1, 5), 0], [\chaos, 0.4, 0.1], [\iter, choice.(0, 5), 0], [\mix, 0.3, 0.1],
	[\tempo, 0.4, 0.1], [\density, 0.45, 0.05], [\gate_amt, 0.8, 0.1], [\decay, 0.5, 0],
	[\cutoff, 0.6, 0.1], [\resonance, 0.3, 0.1], [\echo, 0.3, 0.1], [\reverb, 0.35, 0.1],
	[\quant, 1.0, 0.1], [\smooth, 0.2, 0], [\hold, choice.(1, 2), 0], [\xmod, 0.1, 0.1],
	[\mod_rate, 0.35, 0.1], [\mod_chaos, 0.5, 0.1], [\filt_mod, 0.4, 0.1], [\timb_mod, 0.3, 0.1],
	[\rhy_rate, 0.5, 0.1], [\rhy_chaos, 0.9, 0.1], [\gate_mode, choice.(0, 2), 0], [\div, choice.(1, 6), 0],
	[\accent, 0.5, 0.1], [\attack, 0.1, 0], [\env_filt, 0.4, 0.1], [\sub, 0.25, 0.1],
	[\timbre, 0.4, 0.1], [\drive, 0.2, 0.1], [\echo_time, 0.6, 0.5], [\echo_fb, 0.45, 0.1],
	[\rev_size, 0.75, 0.1], [\fade, 0.3, 0]
];
var def;

def = SynthDef(\bc_chaos, { |out = 0, play = 0, freeze = 0, calm = 0, t_kick = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, base, cv, cIdx, rootS;
	var playEnv, cm, bpm, raw, rate, reset, tick, dv, tclk, rMap, th, rv, above, crossed, hit, nHit;
	var lorHz, lorR, kickT, pX, fX, pos, midiC, midiQ, midi, hold, freq, env, amp, accent, chaosA;
	var timb, src, osc, sig, cut, mix, send, in, wet, verb;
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
	base = sIdx * rowLen;
	rootS = root;
	cv = k[\center];

	playEnv = Lag3UD.kr(play, *(k[\fade].linexp(0, 1, 0.1, 20, nil) * [0.5, 0.8])).squared;
	cm = 1 - Lag3UD.kr(calm, 0.5, 3);                       // calm: 1 -> 0 while held

	// clock: internal, or external 16ths (t_clk, sent by bcknobs from MIDI clock in)
	bpm = k[\tempo].linlin(0, 1, 40, 200, nil);
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	reset = 1 - play;
	tick = PulseCount.kr(raw, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out

	// rhythm: a Henon map (a = RHY_CHAOS 1.0..1.4, kept inside its bounded range) read at
	// every DIV 16ths; LEVEL = above the threshold, CROSS = crossed it since the last read
	dv = Select.kr(pick.(k[\div], 6), [1, 2, 3, 4, 6, 8]);
	tclk = raw * ((tick % dv) < 1);
	rMap = A2K.kr(HenonN.ar((rate / dv * k[\rhy_rate].linexp(0, 1, 0.25, 4, nil)).clip(0.05, 200),
		k[\rhy_chaos].linlin(0, 1, 1.0, 1.4, nil).clip(1.0, 1.4), 0.3)).clip2(1.5) / 1.5;
	th = k[\density].linlin(0, 1, 0.9, -0.9, nil);
	rv = Latch.kr(rMap, tclk);
	above = rv > th;
	crossed = above.absdif(Delay1.kr(above)) > 0;             // (only counted on a read)
	hit = (tclk * Select.kr(pick.(k[\gate_mode], 2), [above, crossed])) + t_kick;
	hit = hit.min(1);

	// pitch: Lorenz x, slow; r = MOD_CHAOS (calm: settles); kick throws it across
	lorHz = k[\mod_rate].linexp(0, 1, 3, 600, nil);
	lorR = k[\mod_chaos].linlin(0, 1, 18, 60, nil) * cm + (20 * (1 - cm));
	kickT = PulseCount.kr(t_kick) % 2;
	pX = (A2K.kr(LorenzL.ar(lorHz, 10, lorR, 2.667, 0.01)) * 1.2).clip2(1);
	fX = (A2K.kr(LorenzL.ar(lorHz * 0.73, 10, lorR * 1.05, 2.667, 0.01, 0.3, 0.2, 0.1)) * 1.2).clip2(1);
	pX = (pX * (1 - (2 * kickT))) * cm.max(0.15);            // kick mirrors the pitch path
	// pitch in steps of the tuning around CENTER, snapped by QUANT
	cIdx = cv.madd(nnK, nnB).floor.clip(0, nnM1);
	pos = (cIdx + (pX * (k[\range] * 24).round)).clip(0, nnM1);
	midiC = Select.kr(isFree, [BufRd.kr(1, tab, base + pos, 0, 2),
		(cv - restT) / (tieT - restT) * octaves * 1200 + (pX * k[\range] * 2400)]);
	midiQ = Select.kr(isFree, [BufRd.kr(1, tab, base + pos.round, 0, 1), midiC]);
	midi = (midiC + ((midiQ - midiC) * k[\quant])).madd(0.01, rootS);
	hold = pick.(k[\hold], 2);                                // FREE / HIT
	midi = Select.kr(hold, [midi, Latch.kr(midi, hit + Impulse.kr(0))]);
	midi = Gate.kr(midi, (cv <= tieT) + Impulse.kr(0));      // TIE: the pitch stops moving
	freq = midi.lag(k[\smooth].linexp(0, 1, 0.005, 3, nil)).midicps;

	// strike envelope: amplitude (GATE_AMT) and filter (ENV_FILT); ACCENT from the map
	accent = Latch.kr(1 + (rv * k[\accent] * 0.8), hit).clip(0.2, 1.8);
	env = EnvGen.kr(Env.perc(k[\attack].linexp(0, 1, 0.001, 0.5, nil), k[\decay].linexp(0, 1, 0.03, 4, nil), 1, -4), hit);
	amp = (env * (accent * k[\gate_amt])) + (1 - k[\gate_amt]);
	amp = amp * (cv >= restT).lag(0.05);
	SendReply.kr(hit * (cv >= restT), '/note', [0, midi, 0, 0, 1, k[\decay].linexp(0, 1, 0.03, 4, nil), (accent * 70).clip(1, 127)]);

	// sound: the map as an oscillator, a SinOscFB, left and right their own map
	chaosA = k[\chaos] * cm;
	{
		var fi = (freq * Select.kr(pick.(k[\iter], 5), [1, 2, 3, 4, 8])).clip(20, 20000);
		var sel = pick.(k[\source], 5);
		src = [[0, 0]].collect { |xi|
			Select.ar(sel, [
				HenonC.ar(fi, chaosA.linlin(0, 1, 1.0, 1.39, nil), 0.3, xi[0], xi[1]) * 0.7,
				LatoocarfianC.ar(fi, chaosA.linlin(0, 1, 0.8, 3, nil), 3, 0.5, 0.5, 0.5 + xi[0], 0.5 + xi[1]) * 0.6,
				FBSineC.ar(fi, 1, chaosA.linlin(0, 1, 0.05, 1.5, nil), 1.1, 0.5, 0.1 + xi[0], 0.1 + xi[1]),
				StandardL.ar(fi, chaosA.linlin(0, 1, 0.3, 4, nil), 0.5 + xi[0], 0 + xi[1]),
				CuspL.ar(fi, 1, chaosA.linlin(0, 1, 1.0, 1.95, nil), xi[0]) * 0.8
			])
		};
		src = LeakDC.ar(src[0]).clip2(1);
	}.value;
	timb = (k[\timbre] + (fX * k[\timb_mod] * cm)).clip(0, 1) * 1.4;
	osc = SinOscFB.ar(freq * (1 + (src * (k[\xmod].squared * 2))), timb);
	sig = (osc * (1 - k[\mix])) + (src * k[\mix]) + SinOsc.ar(freq * 0.5, 0, k[\sub].squared * 0.7);
	sig = (sig * k[\drive].linexp(0, 1, 1, 10, nil)).tanh * k[\drive].linexp(0, 1, 1, 0.4, nil);
	cut = (k[\cutoff].linexp(0, 1, 60, 14000, nil)
		* (2 ** (fX * k[\filt_mod] * 3 * cm))
		* (1 + (env * (k[\env_filt] * 8)))).clip(30, 18000);
	sig = RLPF.ar(sig, cut, k[\resonance].linexp(0, 1, 1.0, 0.08, nil));
	sig = sig * (amp * 0.6);

	// echo: ping-pong (the voice goes in on the left), freeze holds the loop; then the room
	// (one LocalIn: channels 0-1 the echo, 2-5 the room's four delay lines)
	mix = sig ! 2;
	send = sig * k[\echo];
	in = LocalIn.ar(6);
	{
		var fz = freeze.lag(0.1), e = in[0..1];
		var dt = k[\echo_time].linexp(0, 1, 0.05, 1.5, nil);
		var fb = Select.kr(fz > 0.5, [k[\echo_fb] * 0.92, 0.995]);
		wet = DelayL.ar([(send * (1 - fz)) + (e[1] * fb), e[0] * fb], 1.6, dt);
	}.value;
	wet = OnePole.ar(LeakDC.ar(wet), 0.3).tanh;
	mix = mix + (wet * (k[\echo] + freeze).min(1));
	verb = room.(mix, in[2..5], k[\rev_size]);
	LocalOut.ar(wet ++ verb[1]);
	Out.ar(out, (LeakDC.ar(mix + (verb[0] * k[\reverb])) * (k[\amp] * playEnv)).tanh);
});
("bc_chaos: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

// bc_mod: a west-coast voice: a complex oscillator (a modulation oscillator frequency-
// modulating a sine carrier), a wavefolder and a low-pass gate, played by a clocked
// random voltage source whose pitch is snapped to the current tuning (the @tuning
// lines in bc_mod.map; default JUST, root C2). Original patch, core UGens only (runs
// on scsynth 3.11).
//
// Complex oscillator: the modulator (MOD_RATIO of the pitch, or FREE at MOD_HZ; MOD_SHAPE
//   sine to saw-like, MOD_FINE detunes it) phase-modulates the carrier by INDEX. The
//   carrier goes through a sine wavefolder: TIMBRE = how many folds, SYMMETRY = an offset
//   that makes the folds uneven.
// Low-pass gate: every strike pings a vactrol-like decay (DECAY, ATTACK); LPG_MODE VCA =
//   it moves the level, LPF = the filter (OPEN = its cutoff when closed, RES = its
//   resonance), BOTH = both, the Buchla way. ENV_INDEX / ENV_FOLD: how far a strike also
//   opens the modulation index and the folder.
// Random voltages (RANDOM page): at every strike two new values: pitch, CENTER (a step
//   of the tuning: REST = silent, TIE = the pitch stops changing) plus up to RANGE steps
//   either way, snapped by QUANT (0 = unquantized), sliding by GLIDE; and timbre, sent to
//   the index (RV_INDEX) and the folder (RV_FOLD), slewed by SMOOTH. Strikes come on
//   every DIV 16ths of the clock (TEMPO) with chance PROB.
// Buttons: 1 play (fades over FADE), 2 lock (the random voltages loop: the last LOOP
//   values repeat), 3 ping (a strike now, with new values unless locked), 4 hold (hold:
//   the gate stays open).
// MIDI: /note per strike, /clk on each 16th. EXT clock: t_clk from bcknobs.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_mod.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_mod.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_mod.map").split($\n)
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
// modulator ratios; the last choice (FREE) uses MOD_HZ
var ratios = [0.25, 0.5, 1, 1.5, 2, 3, 4, 1.41, 2.76];
var nR = ratios.size + 1;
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
	[\amp, 0.5, 0.1], [\tuning, choice.(justIdx, scales.size), 0], [\center, stepV.(17), 0], [\range, 0.42, 0],
	[\mod_ratio, choice.(4, nR), 0], [\index, 0.35, 0.1], [\timbre, 0.3, 0.1], [\symmetry, 0.5, 0.1],
	[\tempo, 0.45, 0.1], [\prob, 0.7, 0.05], [\decay, 0.45, 0], [\lpg_mode, choice.(1, 3), 0],
	[\glide, 0.15, 0], [\echo, 0.35, 0.1], [\reverb, 0.35, 0.1], [\drive, 0.15, 0.1],
	[\mod_shape, 0.2, 0.1], [\mod_fine, 0.5, 0.1], [\mod_hz, 0.5, 0.1], [\attack, 0.05, 0],
	[\env_index, 0.4, 0.1], [\env_fold, 0.4, 0.1], [\open, 0.2, 0.1], [\res, 0.25, 0.1],
	[\quant, 1.0, 0.1], [\smooth, 0.2, 0], [\loop, choice.(7, 16), 0], [\div, choice.(1, 6), 0],
	[\rv_index, 0.3, 0.1], [\rv_fold, 0.4, 0.1], [\echo_time, 0.5, 0.5], [\echo_fb, 0.45, 0.1],
	[\rev_size, 0.7, 0.1], [\fade, 0.2, 0]
];
var def;

def = SynthDef(\bc_mod, { |out = 0, play = 0, lock = 0, hold = 0, t_ping = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, base, cv, cIdx, rootS;
	var playEnv, bpm, raw, rate, reset, tick, dv, tclk, strike, mem, pos, fresh, rv, rvP, rvT;
	var p, midiC, midiQ, midi, freq, env, e, mode, amp, cut, ix, fold, mr, mf, modu, car, sig;
	var mix, send, in, wet, verb, dec;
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

	// clock: internal, or external 16ths (t_clk, sent by bcknobs from MIDI clock in)
	bpm = k[\tempo].linlin(0, 1, 40, 200, nil);
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	reset = 1 - play;
	tick = PulseCount.kr(raw, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out

	// strikes: every DIV 16ths with chance PROB, or button 3
	dv = Select.kr(pick.(k[\div], 6), [1, 2, 3, 4, 6, 8]);
	tclk = raw * ((tick % dv) < 1);
	strike = ((tclk * (TRand.kr(0, 1, tclk) < k[\prob])) + t_ping).min(1);

	// random voltages: two new values per strike; LOCK replays the last LOOP of them
	mem = LocalBuf(16, 2);
	pos = PulseCount.kr(strike) % (pick.(k[\loop], 16) + 1);
	fresh = [TRand.kr(-1, 1, strike), TRand.kr(-1, 1, strike)];
	rv = Select.kr(lock, [fresh, BufRd.kr(2, mem, pos, 0, 1)]);
	BufWr.kr(rv, mem, pos);
	rvP = rv[0];
	rvT = rv[1].lag(k[\smooth].linexp(0, 1, 0.001, 4, nil));

	// pitch: CENTER + up to RANGE steps, snapped by QUANT; TIE stops it changing
	cIdx = cv.madd(nnK, nnB).floor.clip(0, nnM1);
	p = (cIdx + (rvP * (k[\range] * 24).round)).clip(0, nnM1);
	midiC = Select.kr(isFree, [BufRd.kr(1, tab, base + p, 0, 2),
		(cv - restT) / (tieT - restT) * octaves * 1200 + (rvP * k[\range] * 2400)]);
	midiQ = Select.kr(isFree, [BufRd.kr(1, tab, base + p.round, 0, 1), midiC]);
	midi = (midiC + ((midiQ - midiC) * k[\quant])).madd(0.01, rootS);
	midi = Gate.kr(midi, (cv <= tieT) + Impulse.kr(0));
	freq = midi.lag(k[\glide].linexp(0, 1, 0.001, 2, nil)).midicps;

	// the low-pass gate: a vactrol-like ping (slow attack, decaying tail), or held open
	dec = k[\decay].linexp(0, 1, 0.05, 5, nil);
	env = EnvGen.kr(Env.perc(k[\attack].linexp(0, 1, 0.001, 0.5, nil), dec, 1, -5), strike);
	e = env.max(Lag3UD.kr(hold, 0.05, 0.6)) * (cv >= restT).lag(0.05);
	SendReply.kr(strike * (cv >= restT), '/note', [0, midi, 0, 0, 1, dec * 0.5, 100]);
	mode = pick.(k[\lpg_mode], 3);                            // VCA BOTH LPF
	amp = Select.kr(mode, [e, e.sqrt, 1]);
	cut = Select.kr(mode, [18000,
		k[\open].linexp(0, 1, 40, 2000, nil) * (2 ** (e * 9)),
		k[\open].linexp(0, 1, 40, 2000, nil) * (2 ** (e * 9))]).clip(30, 18000);

	// complex oscillator: modulator -> carrier (phase modulation) -> sine folder
	mr = pick.(k[\mod_ratio], nR);
	mf = Select.kr(mr, (ratios.collect { |r| freq * r }) ++ [k[\mod_hz].linexp(0, 1, 0.1, 2000, nil)])
		* (2 ** ((k[\mod_fine] - 0.5) * 0.25));
	ix = (k[\index].linexp(0, 1, 0.05, 12, nil) * (1 + (env * k[\env_index] * 3)) * (1 + (rvT * k[\rv_index]))).clip(0, 30);
	fold = (k[\timbre] + (env * k[\env_fold]) + (rvT * k[\rv_fold] * 0.5)).clip(0, 1.5);
	modu = SinOscFB.ar(mf.clip(0.01, 18000), k[\mod_shape] * 1.5);
	car = SinOsc.ar(freq, modu * ix);
	sig = ((car * fold.linexp(0, 1.5, 1, 9, nil)) + ((k[\symmetry] - 0.5) * 2)).madd(0.5pi).sin;
	sig = LeakDC.ar(sig);
	sig = (sig * k[\drive].linexp(0, 1, 1, 8, nil)).tanh * k[\drive].linexp(0, 1, 1, 0.5, nil);
	sig = RLPF.ar(sig, cut, k[\res].linexp(0, 1, 1.0, 0.12, nil)) * amp * 0.4;

	// echo: ping-pong (the voice goes in on the left), then the room
	// (one LocalIn: channels 0-1 the echo, 2-5 the room's four delay lines)
	mix = sig ! 2;
	send = sig * k[\echo];
	in = LocalIn.ar(6);
	{
		var fb = k[\echo_fb] * 0.92, el = in[0], er = in[1];
		var dt = k[\echo_time].linexp(0, 1, 0.05, 1.5, nil);
		wet = DelayL.ar([send + (er * fb), el * fb], 1.6, dt);
	}.value;
	wet = OnePole.ar(LeakDC.ar(wet), 0.25).tanh;
	mix = mix + (wet * k[\echo].sqrt);
	verb = room.(mix, in[2..5], k[\rev_size]);
	LocalOut.ar(wet ++ verb[1]);
	Out.ar(out, (LeakDC.ar(mix + (verb[0] * k[\reverb])) * (k[\amp] * playEnv)).tanh);
});
("bc_mod: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

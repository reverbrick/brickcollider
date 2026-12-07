// bc_fm: a four-operator FM voice (three-voice polyphony) that plays either a drone
// chord or a slow generative melody from a palette of pitches in the current tuning
// (the @tuning lines in bc_fm.map; default JUST, root C3). Original patch, core UGens
// only (runs on scsynth 3.11).
//
// Operators: four sines (operator 4 is a SinOscFB with FEEDBACK). Each has a RATIO (a
//   list of useful ratios: whole numbers, halves, and two bell ratios 1.41 / 2.76), a
//   LEVEL and its own envelope (ATTACK, DECAY; SUSTAIN and RELEASE are shared). ALGO
//   routes them (phase modulation, a > b = a modulates b; the carriers are heard):
//   STACK 4>3>2>1 | BRANCH 4>2 3>2 2>1 | FORK 4>3>1 2>1 | PAIRS 4>3 2>1, carriers 1 3 |
//   SHARE 4 modulates 3 2 1 | CHAIN 4>3>2, carriers 1 2 | ORGAN 4>3, carriers 1 2 3 |
//   ADD all four heard. INDEX scales every modulator, TONE is a low-pass on the output.
// MODE MELODY: the clock (TEMPO, DIV 16ths per step) plays a note when a DENSITY coin
//   passes; each note takes the next palette slot of a walk (SIZE slots, STRIDE, PERM =
//   one of 8 fixed orders, DRIFT = chance to move to the next order at each cycle).
//   Notes go round the VOICES (1-3), each lasting GATE (0.25..8 steps).
//   MODE DRONE: the voices hold palette slots of the same walk side by side and move one
//   place along it at every change (AUTO, or button 3), gliding by GLIDE.
// PALETTE: p1..p8 as steps of the tuning over three periods; far left = REST (the step
//   or the voice is silent), far right = TIE (the note goes on / the voice holds).
// Slow automatic changes: at every change (AUTO / button 3) one operator's ratio steps
//   up to RWALK places along the ratio list from its knob (RWALK 0 = the knobs); IMOD
//   lets every modulator's index wander slowly (MOD_RATE). Changes glide over RGLIDE.
// Buttons: 1 play (fades over FADE), 2 freeze (the echo holds its loop), 3 mutate (a
//   change: next order, a ratio step, the drone moves), 4 bright (hold: the index opens).
// MIDI: /note per melody note (or the drone chord at each change), /clk on each 16th,
//   /step frames the palette slot being played. EXT clock: t_clk from bcknobs.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_fm.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_fm.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_fm.map").split($\n)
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
// default palette (JUST from C3): C3 G3 Eb4 Bb3 C4 G4 D4 C5
var palDegs = [0, 7, 15, 10, 12, 19, 14, 24];
// operator ratios (the RATIO knobs' list) and algorithms
var ratios = [0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 5, 6, 7, 8, 1.41, 2.76];
var nR = ratios.size;
// [a43, a42, a32, a41, a31, a21, c1, c2, c3, c4]: a = modulation routes, c = carriers
var algos = [
	[1, 0, 1, 0, 0, 1,  1, 0, 0, 0],   // STACK
	[0, 1, 1, 0, 0, 1,  1, 0, 0, 0],   // BRANCH
	[1, 0, 0, 0, 1, 1,  1, 0, 0, 0],   // FORK
	[1, 0, 0, 0, 0, 1,  1, 0, 1, 0],   // PAIRS
	[1, 1, 0, 1, 0, 0,  1, 1, 1, 0],   // SHARE
	[1, 0, 1, 0, 0, 0,  1, 1, 0, 0],   // CHAIN
	[1, 0, 0, 0, 0, 0,  1, 1, 1, 0],   // ORGAN
	[0, 0, 0, 0, 0, 0,  1, 1, 1, 1]    // ADD
].collect { |a| var c = a.copyToEnd(6); var n = c.sum; a.copyFromStart(5) ++ (c * (n ** -0.6)) };
// 8 orders for every size 1..8: order 0 is in order, 1-7 fixed shuffles
var perms = {
	thisThread.randSeed = 202;
	8.collect { |p| (1..8).collect { |k| var o = (0..k - 1); if(p > 0) { o = o.scramble }; o ++ (0 ! (8 - k)) } }.flat
}.value;
var nv = 3;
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
	[\amp, 0.5, 0.1], [\tuning, choice.(justIdx, scales.size), 0], [\transpose, 0.5, 0], [\mode, choice.(1, 2), 0],
	[\algo, choice.(3, 8), 0], [\index, 0.45, 0.1], [\feedback, 0.25, 0.1], [\tone, 0.7, 0.1],
	[\tempo, 0.3, 0.1], [\density, 0.6, 0.05], [\glide, 0.35, 0], [\auto, choice.(3, 6), 0],
	[\echo, 0.35, 0.1], [\reverb, 0.4, 0.1], [\width, 0.7, 0.1], [\imod, 0.3, 0.1],
	[\op1_ratio, choice.(1, nR), 0], [\op1_level, 0.8, 0.05], [\op1_att, 0.2, 0], [\op1_dec, 0.75, 0],
	[\op2_ratio, choice.(6, nR), 0], [\op2_level, 0.5, 0.05], [\op2_att, 0.1, 0], [\op2_dec, 0.45, 0],
	[\op3_ratio, choice.(1, nR), 0], [\op3_level, 0.55, 0.05], [\op3_att, 0.6, 0], [\op3_dec, 0.8, 0],
	[\op4_ratio, choice.(3, nR), 0], [\op4_level, 0.45, 0.05], [\op4_att, 0.45, 0], [\op4_dec, 0.7, 0],
] ++ 8.collect { |i| [("p" ++ (i + 1)).asSymbol, stepV.(palDegs[i]), 0] } ++ [
	[\size, 1.0, 0], [\stride, 0, 0], [\perm, 0, 0], [\drift, 0.3, 0],
	[\div, choice.(1, 6), 0], [\gate, 0.45, 0], [\sustain, 0.6, 0], [\release, 0.6, 0],
	[\voices, choice.(2, 3), 0], [\rwalk, 0.34, 0], [\mod_rate, 0.3, 0.1], [\rglide, 0.4, 0],
	[\echo_time, 0.55, 0.5], [\echo_fb, 0.45, 0.1], [\rev_size, 0.8, 0.1], [\fade, 0.3, 0]
];
var def;

def = SynthDef(\bc_fm, { |out = 0, play = 0, freeze = 0, bright = 0, t_mutate = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, rootS, decode, pal;
	var playEnv, isMel, bpm, raw, rate, reset, tick, dv, stepDur, tclk, go, sz, st, c, m, w, wrap;
	var evo, mutN, pSel, permBuf, permAt, slot, vMel, isRest, isTie, trig, tieGo, rr, nVo;
	var glen, gl, autoT, changeT, dpos, opSel, rw, rOn, rgl, ratio, lev, att, dec, sus, rel;
	var ixK, wander, aK, cK, fb, sig, notesD, slotsD, mix, send, in, wet, verb;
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
	isMel = pick.(k[\mode], 2);                               // 0 DRONE, 1 MELODY
	nVo = pick.(k[\voices], 3) + 1;

	// clock: internal, or external 16ths (t_clk, sent by bcknobs from MIDI clock in)
	bpm = k[\tempo].linlin(0, 1, 40, 160, nil);
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	reset = 1 - play;
	tick = PulseCount.kr(raw, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out

	// changes: AUTO (not at the very start) or button 3
	autoT = Impulse.kr(Select.kr(pick.(k[\auto], 6), [0, 1/64, 1/32, 1/16, 1/8, 1/4]))
		* (k[\auto] >= (1/6)) * (Line.kr(0, 1, 0.5) >= 1);
	changeT = (autoT * play) + t_mutate;
	mutN = PulseCount.kr(t_mutate);

	// the walk through the palette (both modes)
	dv = Select.kr(pick.(k[\div], 6), [1, 2, 3, 4, 6, 8]);
	stepDur = dv / rate;
	tclk = raw * ((tick % dv) < 1);
	go = tclk * (TRand.kr(0, 1, tclk) < k[\density]) * isMel;
	sz = 1 + (k[\size] * 7).round;
	st = 1 + (k[\stride] * 6).round;
	c = PulseCount.kr(go, reset) - 1;
	m = c.max(0) % sz;
	w = (m * st) % sz;
	wrap = go * (m < 1) * (c > 0);
	evo = PulseCount.kr(wrap * (TRand.kr(0, 1, wrap) < k[\drift]));
	pSel = ((k[\perm] * 7).round + evo + mutN) % 8;
	permBuf = LocalBuf.newFrom(perms);
	permAt = { |pos| BufRd.kr(1, permBuf, (pSel * 8 + (sz - 1)) * 8 + pos, 0, 1) };

	// MELODY: the slot, REST / TIE, the voice it goes to
	slot = permAt.(w);
	vMel = Select.kr(slot, pal);
	isRest = vMel < restT;
	isTie = vMel > tieT;
	trig = go * (1 - isRest) * (1 - isTie);
	tieGo = go * isTie;
	rr = (PulseCount.kr(trig) - 1).max(0) % nVo;
	glen = k[\gate].linexp(0, 1, 0.25, 8, nil) * stepDur;
	gl = k[\glide].linexp(0, 1, 0.01, 8, nil);
	SendReply.kr(trig, '/note', [0, decode.(vMel), 0, 0, 1, glen, 90]);
	SendReply.kr(trig, '/step', slot);

	// DRONE: the voices hold consecutive places of the walk; each change moves them on
	dpos = PulseCount.kr(changeT * (1 - isMel));
	slotsD = nv.collect { |v| permAt.(((dpos + v) * st) % sz) };
	notesD = slotsD.collect { |s| var vv = Select.kr(s, pal); [decode.(vv), vv] };
	{
		var dT = (changeT + (HPZ1.kr(play) > 0)) * (1 - isMel);
		SendReply.kr(dT, '/note', [0] ++ notesD.collect(_[0]) ++ [nVo, 4, 70]);
		SendReply.kr(dT, '/step', slotsD[0]);
	}.value;

	// operators: ratio (with the slow walk), level, envelope
	opSel = TIRand.kr(0, 3, changeT);
	rw = (k[\rwalk] * 3).round;
	rgl = k[\rglide].linexp(0, 1, 0.01, 10, nil);
	ratio = 4.collect { |i|
		var tr = changeT * (opSel.absdif(i) < 0.5);
		var off = TIRand.kr(rw.neg, rw, tr) * (PulseCount.kr(tr) > 0);
		Select.kr((pick.(k["op%_ratio".format(i + 1).asSymbol], nR) + off).fold(0, nR - 1), ratios).lag(rgl)
	};
	lev = 4.collect { |i| k["op%_level".format(i + 1).asSymbol].squared };
	att = 4.collect { |i| k["op%_att".format(i + 1).asSymbol].linexp(0, 1, 0.002, 8, nil) };
	dec = 4.collect { |i| k["op%_dec".format(i + 1).asSymbol].linexp(0, 1, 0.02, 10, nil) };
	sus = k[\sustain];
	rel = k[\release].linexp(0, 1, 0.05, 10, nil);
	// INDEX (and the bright button) scale every modulator; IMOD wanders each one slowly
	ixK = k[\index].linexp(0, 1, 0.3, 20, nil) * (1 + (Lag3UD.kr(bright, 0.3, 1.5) * 2));
	wander = 4.collect { |i|
		(1 + (LFNoise2.kr(k[\mod_rate].linexp(0, 1, 0.01, 2, nil) * (1 + (i * 0.17))) * k[\imod] * 1.2)).max(0)
	};
	aK = 6.collect { |j| Select.kr(pick.(k[\algo], 8), algos.collect(_[j])) };
	cK = 4.collect { |j| Select.kr(pick.(k[\algo], 8), algos.collect(_[6 + j])) };
	fb = k[\feedback] * 1.6;

	sig = nv.collect { |v|
		var on = v < nVo;
		var trg = trig * (rr.absdif(v) < 0.5);
		var timer = EnvGen.kr(Env([0, 1, 1, 0], [0, 1, 0]), trg + (tieGo * (rr.absdif(v) < 0.5)), timeScale: glen);
		var gM = timer * (1 - trg) * on;                     // a new note dips one block: retrigger
		var gD = play * on * (notesD[v][1] >= restT);
		var gate = Select.kr(isMel, [gD, gM]);
		var nM = Latch.kr(decode.(vMel), trg + Impulse.kr(0));
		var nD = Gate.kr(notesD[v][0], (notesD[v][1] <= tieT) + Impulse.kr(0));
		var f = Select.kr(isMel, [nD, nM]).lag(gl).midicps;
		var env = 4.collect { |i| EnvGen.kr(Env.adsr(att[i], dec[i], sus, rel), gate) };
		var lc = 4.collect { |i| lev[i] * env[i] };         // heard level
		var lm = 4.collect { |i| lc[i] * ixK * wander[i] };  // modulation index (radians)
		var fr = ratio.collect { |r| (f * r).min(20000) };
		var o4 = SinOscFB.ar(fr[3], fb);
		var o3 = SinOsc.ar(fr[2], o4 * (aK[0] * lm[3]));
		var o2 = SinOsc.ar(fr[1], (o4 * (aK[1] * lm[3])) + (o3 * (aK[2] * lm[2])));
		var o1 = SinOsc.ar(fr[0], (o4 * (aK[3] * lm[3])) + (o3 * (aK[4] * lm[2])) + (o2 * (aK[5] * lm[1])));
		var o = (o1 * (cK[0] * lc[0])) + (o2 * (cK[1] * lc[1])) + (o3 * (cK[2] * lc[2])) + (o4 * (cK[3] * lc[3]));
		Pan2.ar(o, [-0.6, 0.6, 0][v] * k[\width])
	}.sum * 0.45;

	sig = LPF.ar(sig, k[\tone].linexp(0, 1, 300, 18000, nil));
	mix = sig;

	// echo: ping-pong, freeze holds the loop; then a room
	// (one LocalIn: channels 0-1 the echo, 2-5 the room's four delay lines)
	send = sig * k[\echo];
	in = LocalIn.ar(6);
	{
		var fz = freeze.lag(0.1), e = in[0..1];
		var dt = k[\echo_time].linexp(0, 1, 0.05, 1.5, nil);
		wet = DelayL.ar(((send + (e * (k[\echo_fb] * 0.92))) * (1 - fz)) + (e * 0.995 * fz), 1.6, dt);
	}.value;
	wet = OnePole.ar(LeakDC.ar(wet), 0.3).tanh;
	mix = mix + (wet * (k[\echo] + freeze).min(1));
	verb = room.(mix, in[2..5], k[\rev_size]);
	LocalOut.ar(wet.reverse ++ verb[1]);
	Out.ar(out, (LeakDC.ar(mix + (verb[0] * k[\reverb])) * (k[\amp] * playEnv)).tanh);
});
("bc_fm: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

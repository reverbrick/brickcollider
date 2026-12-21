// bc_score: the mixer for Strudel scores played by picoterm, the PicoCalc live-coding
// terminal (github.com/reverbrick/picocalc-sclang-terminal). rustel plays the score;
// its lanes arrive in four groups, each on a stereo bus of its own.
//
// Bus contract (fixed numbers, in picoterm's half of scsynth's buses; picoterm's
// rustel.scd writes them):
//   audio 1012 + 2g     stereo, group g: 0 synth, 1 kick, 2 bass, 3 perc
//   control 16024       seconds per bar, written by picoterm; 0 = unknown
//   control 16025 + g   throw: 1 = all of group g goes to the delay, whatever its FX knob says
//   control 16029       drop: 1 = no kick and no bass
//   control 16030       repeat: the last part of the dry mix again and again, this long (in
//                       bars); 0 = off
// picoterm also plays the four groups to the output, so that scores sound with any
// patch. This patch takes that away again and puts its own mix there: the output is
// "mix - dry". Nothing has to be switched when the patch changes. The knobs' starting
// values leave the score as it is.
// Compile: sclang bc_score.scd <outdir>
(
var groups = [\synth, \kick, \bass, \perc];
var specs = [
	[\kick, 0.7, 0.05], [\bass, 0.7, 0.05], [\synth, 0.7, 0.05], [\perc, 0.7, 0.05],
	[\kick_filt, 0.5, 0.1], [\bass_filt, 0.5, 0.1], [\synth_filt, 0.5, 0.1], [\perc_filt, 0.5, 0.1],
	[\kick_drive, 0, 0.1], [\bass_drive, 0, 0.1], [\synth_drive, 0, 0.1], [\perc_drive, 0, 0.1],
	[\kick_fx, 0, 0.1], [\bass_fx, 0, 0.1], [\synth_fx, 0, 0.1], [\perc_fx, 0, 0.1],
	[\bass_duck, 0, 0.1], [\synth_duck, 0, 0.1], [\perc_duck, 0, 0.1], [\duck_time, 0.5, 0.1],
	[\delay_time, 0.5, 0], [\delay_fb, 0.4, 0.1], [\delay_tone, 0.5, 0.1], [\delay_mix, 0.4, 0.1],
	[\rev_size, 0.6, 0.1], [\rev_damp, 0.5, 0.1], [\reverb, 0.3, 0.1], [\low_cut, 0, 0.1],
	[\amp, 0.7, 0.05], [\filter, 1, 0.1], [\delay_drive, 0, 0.1], [\delay_wow, 0, 0.3], [\glue, 0, 0.1],
	[\delay_fine, 0.5, 0.1]
];
var def = SynthDef(\bc_score, { |out = 0|
	var k = (), kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var mix = { |dry, wet, x| dry + ((wet - dry) * x) };
	var ins, dry, env, sig, send, bar, dtime, dl, verb, back, gain, wow, throw, drop, rep, loop, env2, thr;
	// left of the centre a low-pass closes, right of it a high-pass; in the centre: nothing
	// One filter that is either: the coefficients of RLPF and RHPF (rq 0.7), worked out here,
	// because both of them for 8 channels cost a fifth of the patch
	var filt = { |sig, x|
		var hi = x > 0.5, on = (((x - 0.5).abs - 0.02) * 25).clip(0, 1);
		var w = Select.kr(hi, [(x * 2).clip(0, 1).linexp(0, 1, 80, 18000), ((x - 0.5) * 2).clip(0, 1).linexp(0, 1, 20, 6000)]) * 2pi / SampleRate.ir;
		var d = (w * 0.35).tan, c = (1 - d) / (1 + d), b1 = (1 + c) * w.cos, dir = 1 - (2 * hi), a0 = (1 + c - (b1 * dir)) * 0.25;
		mix.(sig, SOS.ar(sig, a0, a0 * 2 * dir, a0, b1, c.neg), on)
	};
	var drive = { |sig, d| var g = 1 + (d * 12); mix.(sig, (sig * g).tanh / g.sqrt, (d * 10).clip(0, 1)) };
	specs.do { |s, i| k[s[0]] = kv[i] };

	ins = groups.collect { |g, i| In.ar(1012 + (2 * i), 2) };
	dry = ins.sum;
	// the kick as it comes in pushes the others down, also when its own level is at 0
	env = Amplitude.ar(ins[1].sum * 0.5, 0.002, k[\duck_time].linexp(0, 1, 0.04, 0.6));
	env = (env * 3).clip(0, 1);
	throw = Lag.kr(In.kr(16025, 4), 0.01);
	drop = 1 - Lag.kr(In.kr(16029).clip(0, 1), 0.006);
	ins = ins.collect { |x, i|
		var g = groups[i];
		x = filt.(x, k[(g ++ "_filt").asSymbol]);
		x = drive.(x, k[(g ++ "_drive").asSymbol]);
		if(g != \kick) { x = x * (1 - (env * k[(g ++ "_duck").asSymbol])) };
		x = x * (k[g] / 0.7).squared;
		if([\kick, \bass].includes(g)) { x * drop } { x }
	};
	sig = ins.sum;
	send = groups.collect { |g, i| ins[i] * k[(g ++ "_fx").asSymbol].squared.max(throw[i]) }.sum;

	// delay: a fraction of the bar (2 s if picoterm hasn't said)
	bar = In.kr(16024);
	bar = Select.kr(bar > 0.05, [2, bar]);
	// repeat: a comb without loss whose input is shut holds its last `rep` bars and plays them on
	rep = In.kr(16030);
	loop = rep > 0;
	sig = mix.(sig, CombN.ar(sig * (1 - loop), 2, (Select.kr(loop, [1/8, rep]) * bar).clip(0.02, 2), loop * inf.min(1e9)), Lag.kr(loop, 0.003));
	dtime = Select.kr((k[\delay_time] * 6).floor.clip(0, 5), [1/16, 1/8, 3/16, 1/4, 3/8, 1/2]) * bar
		* (2 ** ((k[\delay_fine] - 0.5) * 0.83));   // fine: 0.75 to 1.33 times the note, 0.5 = exactly
	dl = LocalIn.ar(2);
	// DRIVE: each repeat goes through the tape again, louder than it would fade, and loses its
	// lows. The loop always fades in the end (0.97), so it can't run away
	back = dl.reverse;
	gain = 1 + (k[\delay_drive] * 8);
	back = mix.(back * k[\delay_fb] * 0.95,
		HPF.ar((back * gain).tanh / gain, 110) * (k[\delay_fb] * 0.95 * gain.pow(0.2)).min(0.97),
		(k[\delay_drive] * 10).clip(0, 1));
	// WOW: the tape's speed drifts slowly and flutters a little, up to some 5 ms
	wow = k[\delay_wow].squared * ((SinOsc.kr(0.55) * 0.0022) + (LFNoise2.kr(0.9) * 0.0025) + (SinOsc.kr(6.3) * 0.00015));
	dl = DelayC.ar(send + back, 2.5, (Lag.kr(dtime.clip(0.01, 2.5), 0.3) + wow).clip(0.005, 2.5));
	dl = LPF.ar(dl, k[\delay_tone].linexp(0, 1, 800, 16000));
	LocalOut.ar(dl);
	verb = FreeVerb2.ar(*((send + (dl * 0.5)) ++ [1, k[\rev_size], k[\rev_damp]]));
	sig = sig + (dl * k[\delay_mix]) + (verb * k[\reverb] * 2);

	// glue: a slow compressor over everything, with its level made up, into soft saturation
	thr = k[\glue].linexp(0, 1, 0.3, 0.06);
	env2 = Amplitude.kr(HPF.ar(sig.sum * 0.5, 90), 0.012, 0.16).max(thr) / thr;
	gain = env2.pow(-0.6) * (0.3 / thr).pow(0.42) * 1.3;
	sig = mix.(sig, (sig * gain).tanh * (1 / 1.3), (k[\glue] * 10).clip(0, 1));

	sig = mix.(sig, HPF.ar(sig, k[\low_cut].linexp(0, 1, 15, 600)), (k[\low_cut] * 25).clip(0, 1));
	sig = mix.(sig, LPF.ar(sig, k[\filter].linexp(0, 1, 150, 18000)), ((1 - k[\filter]) * 25).clip(0, 1));
	Out.ar(out, (sig * (k[\amp] / 0.7).squared) - dry);
});
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

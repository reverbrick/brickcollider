// bc_score: the mixer for Strudel scores played by picoterm, the PicoCalc live-coding
// terminal (github.com/reverbrick/picocalc-sclang-terminal). rustel plays the score;
// its lanes arrive in four groups, each on a stereo bus of its own.
//
// Bus contract (fixed numbers, in picoterm's half of scsynth's buses; picoterm's
// rustel.scd writes them):
//   audio 1012 + 2g     stereo, group g: 0 synth, 1 kick, 2 bass, 3 perc
//   control 16024       seconds per bar, written by picoterm; 0 = unknown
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
	[\amp, 0.7, 0.05], [\filter, 1, 0.1], [\delay_drive, 0, 0.1], [\delay_wow, 0, 0.3]
];
var def = SynthDef(\bc_score, { |out = 0|
	var k = (), kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var mix = { |dry, wet, x| dry + ((wet - dry) * x) };
	var ins, dry, env, sig, send, bar, dtime, dl, verb, back, gain, wow;
	// left of the centre a low-pass closes, right of it a high-pass; in the centre: nothing
	var filt = { |sig, x|
		var lo = RLPF.ar(sig, (x * 2).clip(0, 1).linexp(0, 1, 80, 18000), 0.7);
		var hi = RHPF.ar(sig, ((x - 0.5) * 2).clip(0, 1).linexp(0, 1, 20, 6000), 0.7);
		mix.(mix.(sig, lo, ((0.48 - x) * 25).clip(0, 1)), hi, ((x - 0.52) * 25).clip(0, 1))
	};
	var drive = { |sig, d| var g = 1 + (d * 12); mix.(sig, (sig * g).tanh / g.sqrt, (d * 10).clip(0, 1)) };
	specs.do { |s, i| k[s[0]] = kv[i] };

	ins = groups.collect { |g, i| In.ar(1012 + (2 * i), 2) };
	dry = ins.sum;
	// the kick as it comes in pushes the others down, also when its own level is at 0
	env = Amplitude.ar(ins[1].sum * 0.5, 0.002, k[\duck_time].linexp(0, 1, 0.04, 0.6));
	env = (env * 3).clip(0, 1);
	ins = ins.collect { |x, i|
		var g = groups[i];
		x = filt.(x, k[(g ++ "_filt").asSymbol]);
		x = drive.(x, k[(g ++ "_drive").asSymbol]);
		if(g != \kick) { x = x * (1 - (env * k[(g ++ "_duck").asSymbol])) };
		x * (k[g] / 0.7).squared
	};
	sig = ins.sum;
	send = groups.collect { |g, i| ins[i] * k[(g ++ "_fx").asSymbol].squared }.sum;

	// delay: a fraction of the bar (2 s if picoterm hasn't said)
	bar = In.kr(16024);
	bar = Select.kr(bar > 0.05, [2, bar]);
	dtime = Select.kr((k[\delay_time] * 6).floor.clip(0, 5), [1/16, 1/8, 3/16, 1/4, 3/8, 1/2]) * bar;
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

	sig = mix.(sig, HPF.ar(sig, k[\low_cut].linexp(0, 1, 15, 600)), (k[\low_cut] * 25).clip(0, 1));
	sig = mix.(sig, LPF.ar(sig, k[\filter].linexp(0, 1, 150, 18000)), ((1 - k[\filter]) * 25).clip(0, 1));
	Out.ar(out, (sig * (k[\amp] / 0.7).squared) - dry);
});
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

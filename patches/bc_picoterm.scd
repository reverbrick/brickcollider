// bc_picoterm: the mixer for picoterm, the PicoCalc live-coding terminal
// (github.com/reverbrick/picocalc-sclang-terminal). Its mini tracks (`d1 bd ~ sd ~`,
// `bass 0 3 <5 7>`) play in picoterm's own sclang; while this patch is loaded they
// send their audio here instead of to the output, one stereo bus per group, and
// read this patch's SOUND knobs from control buses. So the Brick's screen and the
// knobs control a piece being written on the PicoCalc.
//
// Bus contract (fixed numbers, in picoterm's half of scsynth's buses; picoterm's
// mini.scd reserves them):
//   audio 1000 + 2g     stereo, group g: 0 drums, 1 bass, 2 lead, 3 pad, 4 pluck, 5 bell
//   control 16000 + 4g  per group: [cut, res, rel, -] knob positions, 0.5 = neutral
//                       (drums: [tune, decay, -, -])
//   control 16024       seconds per bar (cycle), written by picoterm; 0 = unknown
// Tracks play in picoterm's group at the head of the server, ahead of this node.
// Without this patch, picoterm sends the tracks straight to the output.
// Compile: sclang bc_picoterm.scd <outdir>
(
var groups = [\drums, \bass, \lead, \pad, \pluck, \bell];
var specs = [
	[\bass_cut, 0.5, 0.1], [\bass_res, 0.5, 0.1], [\bass_rel, 0.5, 0], [\bass_drive, 0, 0.1],
	[\lead_cut, 0.5, 0.1], [\lead_res, 0.5, 0.1], [\lead_rel, 0.5, 0], [\lead_drive, 0, 0.1],
	[\pad_cut, 0.5, 0.1], [\pad_res, 0.5, 0.1], [\pad_rel, 0.5, 0], [\pad_width, 0.3, 0.1],
	[\drum_tune, 0.5, 0], [\drum_decay, 0.5, 0], [\drum_tone, 0.5, 0.1], [\drum_drive, 0, 0.1],
	[\drums, 0.7, 0.1], [\bass, 0.7, 0.1], [\lead, 0.7, 0.1], [\pad, 0.7, 0.1],
	[\pluck, 0.7, 0.1], [\bell, 0.7, 0.1], [\amp, 0.7, 0.1], [\filter, 1, 0.1],
	[\drums_fx, 0.1, 0.1], [\bass_fx, 0, 0.1], [\lead_fx, 0.3, 0.1], [\pad_fx, 0.4, 0.1],
	[\pluck_fx, 0.4, 0.1], [\bell_fx, 0.4, 0.1], [\pluck_rel, 0.5, 0], [\bell_rel, 0.5, 0],
	[\delay_time, 0.5, 0], [\delay_fb, 0.4, 0.1], [\delay_tone, 0.5, 0.1], [\delay_mix, 0.4, 0.1],
	[\rev_size, 0.6, 0.1], [\rev_damp, 0.5, 0.1], [\reverb, 0.3, 0.1], [\low_cut, 0, 0.1]
];
var def = SynthDef(\bc_picoterm, { |out = 0|
	var k = (), kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var drive = { |sig, d| var g = 1 + (d * 12); (sig * g).tanh / g.sqrt.max(1) };
	var sig, ins, send, bar, dtime, dl, verb;
	specs.do { |s, i| k[s[0]] = kv[i] };

	// what the tracks' synths read: knob positions per group
	Out.kr(16000, [k[\drum_tune], k[\drum_decay], 0.5, 0.5]);
	Out.kr(16004, [k[\bass_cut], k[\bass_res], k[\bass_rel], 0.5]);
	Out.kr(16008, [k[\lead_cut], k[\lead_res], k[\lead_rel], 0.5]);
	Out.kr(16012, [k[\pad_cut], k[\pad_res], k[\pad_rel], 0.5]);
	Out.kr(16016, [0.5, 0.5, k[\pluck_rel], 0.5]);
	Out.kr(16020, [0.5, 0.5, k[\bell_rel], 0.5]);

	ins = groups.collect { |g, i| In.ar(1000 + (2 * i), 2) };
	// per group colour: drums tone (left = darker, right = thinner) and drive,
	// bass and lead drive, pad width
	ins[0] = HPF.ar(LPF.ar(ins[0], (k[\drum_tone] * 2).clip(0, 1).linexp(0, 1, 400, 20000)),
		((k[\drum_tone] - 0.5) * 2).clip(0, 1).linexp(0, 1, 20, 3000));
	ins[0] = drive.(ins[0], k[\drum_drive]);
	ins[1] = drive.(ins[1], k[\bass_drive]);
	ins[2] = drive.(ins[2], k[\lead_drive]);
	ins[3] = ins[3] + (k[\pad_width] * [DelayN.ar(ins[3][1], 0.03, 0.013), DelayN.ar(ins[3][0], 0.03, 0.019).neg] * 0.7);
	ins = ins.collect { |x, i| x * (k[groups[i]] / 0.7).squared };

	sig = ins.sum;
	send = groups.collect { |g, i| ins[i] * k[(g ++ "_fx").asSymbol].squared }.sum;

	// delay: a fraction of picoterm's bar (2 s if picoterm hasn't said)
	bar = In.kr(16024);
	bar = Select.kr(bar > 0.05, [2, bar]);
	dtime = Select.kr((k[\delay_time] * 6).floor.clip(0, 5), [1/16, 1/8, 3/16, 1/4, 3/8, 1/2]) * bar;
	dl = LocalIn.ar(2);
	dl = DelayC.ar(send + (dl.reverse * k[\delay_fb] * 0.95), 2.5, Lag.kr(dtime.clip(0.01, 2.5), 0.3));
	dl = LPF.ar(dl, k[\delay_tone].linexp(0, 1, 800, 16000));
	LocalOut.ar(dl);

	verb = FreeVerb2.ar(*((send + (dl * 0.5)) ++ [1, k[\rev_size], k[\rev_damp]]));
	sig = sig + (dl * k[\delay_mix]) + (verb * k[\reverb] * 2);

	sig = LPF.ar(sig, k[\filter].linexp(0, 1, 150, 20000));
	sig = HPF.ar(sig, k[\low_cut].linexp(0, 1, 15, 600));
	Out.ar(out, Limiter.ar(sig * (k[\amp] / 0.7).squared, 0.95));
});
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

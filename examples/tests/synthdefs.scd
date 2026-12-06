// BrickCollider test SynthDefs (original code, core UGens only, no sc3-plugins).
// Compile off-device with headless sclang (in CI); the .scsyndef files go to the Brick:
//   sclang examples/tests/synthdefs.scd            -> writes to ./build/synthdefs/
// Then on the Brick, scsynth plays them over OSC only (/d_load, /s_new, /n_set).
(
var dir = thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs");
File.mkdir(dir);

// Phase 3 step 3: continuous test oscillator. Quiet by default (amp 0.1).
SynthDef(\bc_sine, { |out = 0, freq = 440, amp = 0.1|
	Out.ar(out, SinOsc.ar(freq, 0, amp).dup);
}).writeDefFile(dir);

// Left/right channel check: alternates channels every second.
SynthDef(\bc_lr, { |out = 0, freq = 660, amp = 0.1|
	var gate = LFPulse.kr(0.5);
	Out.ar(out, SinOsc.ar(freq, 0, amp) * [gate, 1 - gate]);
}).writeDefFile(dir);

// CPU load scaler: start N of these (/s_new bc_load ...) and watch the avg/peak CPU
// that /status reports, to find the voice ceiling at each buffer size.
SynthDef(\bc_load, { |out = 0, freq = 110, amp = 0.01|
	var sig = Saw.ar(freq * [1, 1.003, 0.997]).sum;
	sig = RLPF.ar(sig, LFNoise1.kr(0.3).exprange(300, 3000), 0.3);
	Out.ar(out, (sig * amp).dup);
}).writeDefFile(dir);

// Feedback loop through a delay (LocalIn/LocalOut). Tests stability and denormals.
SynthDef(\bc_fbdelay, { |out = 0, freq = 220, amp = 0.1, time = 0.3, fb = 0.6|
	var in = LocalIn.ar(2);
	var src = Decay2.ar(Impulse.ar(1), 0.01, 0.3) * SinOsc.ar(freq);
	var sig = DelayC.ar(src + (in * fb.clip(0, 0.95)), 1, time.lag(0.1));
	sig = LeakDC.ar(sig);
	LocalOut.ar(sig.reverse);
	Out.ar(out, (sig * amp).tanh);
}).writeDefFile(dir);

// Phase 4 performance patch: the four sliders as named controls, plus play and freeze.
// All state lives in scsynth; the UI only sends /n_set with these names.
SynthDef(\bc_perf, { |out = 0, amp = 0.2, play = 0, freeze = 0,
	filter = 0.5, resonance = 0.2, delay = 0.3, feedback = 0.4|
	var trig = Impulse.kr(4) * play;
	var note = Demand.kr(trig, 0, Dseq([0, 3, 7, 10, 12, 10, 7, 3], inf));
	var src = Saw.ar((48 + note).midicps * [1, 1.005]).sum
		* EnvGen.kr(Env.perc(0.005, 0.25), trig);
	var cutoff = filter.linexp(0, 1, 80, 12000).lag(0.05);
	var rq = resonance.linlin(0, 1, 1.0, 0.05).lag(0.05);
	var wet, in = LocalIn.ar(2);
	src = RLPF.ar(src, cutoff, rq);
	// freeze: hold the delay loop (no new input, feedback at about 1)
	wet = DelayC.ar(src * (1 - freeze) + (in * Select.kr(freeze, [feedback.clip(0, 0.95), 0.999])),
		2, delay.linexp(0, 1, 0.02, 1.5).lag(0.2));
	wet = LeakDC.ar(wet);
	LocalOut.ar(wet.reverse);
	Out.ar(out, ((src + wet) * amp).tanh);
}).writeDefFile(dir);

("wrote SynthDefs to " ++ dir).postln;
0.exit;
)

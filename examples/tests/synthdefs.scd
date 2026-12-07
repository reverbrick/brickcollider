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

// bc_perf moved to patches/bc_perf.scd (with its knob map).

// Recorder used by bcknobs (Y button): writes the main output (bus 0-1) into a buffer
// that /b_write opened as a file (leaveOpen). Started at the tail of the root group.
SynthDef(\bc_rec, { |buf = 900|
	DiskOut.ar(buf, In.ar(0, 2));
}).writeDefFile(dir);

// Instrument level used by bcknobs (SYS VOLUME): scales the main output (bus 0-1) after
// the patch, up to +12 dB, with a limiter so the boost cannot clip. At the tail of the
// root group, before bc_rec (so recordings are what you hear).
SynthDef(\bc_master, { |gain = 1|
	var sig = In.ar(0, 2) * gain.lag(0.05);
	ReplaceOut.ar(0, Limiter.ar(sig, 0.98, 0.005));
}).writeDefFile(dir);


("wrote SynthDefs to " ++ dir).postln;
0.exit;
)

// bc_drift: generative 16-step dub voice + drone + kick, tempo-synced ping-pong
// delay and reverb. Original patch, core UGens only (runs on scsynth 3.11).
// Knobs (bc_drift.map), rows of four:
//   tempo   density  pitch     spread      sequencer: speed, how many steps play,
//                                          root note, melodic range
//   cutoff  resonance envamt   decay       filter and envelope of the voice
//   wave    sub      drone     kick        saw<->pulse, sub octave, pad, kick level
//   delay   feedback reverb    amp         synced delay (1/16..1/2), loop, room, master
// Controller buttons 1-4: play (toggle), freeze the delay loop (toggle),
//   mutate: draw a new pattern (trigger), fill: double time while held
// Compile: sclang bc_drift.scd <outdir>   (scripts/push-synth.sh does this)
(
SynthDef(\bc_drift, { |out = 0, amp = 0.3, play = 1, freeze = 0, fill = 0, t_mutate = 0,
	tempo = 0.4, density = 0.6, pitch = 0.5, spread = 0.5,
	cutoff = 0.4, resonance = 0.3, envamt = 0.5, decay = 0.3,
	wave = 0.3, sub = 0.3, drone = 0.2, kick = 0.5,
	delay = 0.6, feedback = 0.45, reverb = 0.25|

	var bpm = tempo.linlin(0, 1, 60, 170).lag(0.1);
	var beat = 60 / bpm;
	var clock = Impulse.kr(4 / beat * (1 + fill)) * play;     // 16th notes
	var step = Stepper.kr(clock, 0, 0, 15);
	var scale = [0, 3, 5, 7, 10, 12, 15, 17, 19, 22];          // minor pentatonic
	// one random value per step; X (t_mutate) draws a new pattern
	var degs = Array.fill(16, { TIRand.kr(0, 9, t_mutate) });
	var octs = Array.fill(16, { TIRand.kr(-1, 1, t_mutate) });
	var chance = Array.fill(16, { TRand.kr(0, 1, t_mutate) });
	var on = max(Select.kr(step, chance) < density, step < 1);   // step 1 always plays
	var trig = clock * on;
	var note = Select.kr((Select.kr(step, degs) * spread).round, scale)
		+ (Select.kr(step, octs) * 12 * (spread > 0.7));
	var root = 36 + pitch.linlin(0, 1, -12, 12).round;
	var freq = (root + 12 + note).midicps.lag(0.015);
	var env = EnvGen.kr(Env.perc(0.003, decay.linexp(0, 1, 0.05, 1.6)), trig);
	var osc, fc, voice, pad, kt, kickSig, dtime, in, wet, mix, verb;

	osc = XFade2.ar(Saw.ar(freq * [1, 1.006]).sum, Pulse.ar(freq * [0.997, 1.003], 0.3).sum, wave * 2 - 1) * 0.35;
	osc = osc + (SinOsc.ar(freq / 2) * sub * 0.8);
	fc = (cutoff.linexp(0, 1, 60, 9000).lag(0.05) * (1 + (envamt * 10 * env))).clip(30, 16000);
	voice = RLPF.ar(osc, fc, resonance.linlin(0, 1, 0.9, 0.08).lag(0.05)) * env;

	pad = Splay.ar(Saw.ar(root.midicps.lag(0.5) * [1, 1.003, 1.5, 2.002, 2.997])) * 0.12;
	pad = LPF.ar(pad, LFNoise1.kr(0.07).exprange(300, 1500)) * drone.lag(0.1);

	kt = clock * ((step % 4) < 1);                                // four on the floor
	kickSig = SinOsc.ar(42 + (EnvGen.kr(Env.perc(0.001, 0.07), kt) * 140))
		* EnvGen.kr(Env.perc(0.002, 0.35), kt) * kick;

	// delay: 1/16, 1/8, dotted 1/8, 1/4, dotted 1/4, 1/2 of a beat, ping-pong
	dtime = (Select.kr((delay * 5).round, [0.25, 0.5, 0.75, 1, 1.5, 2]) * beat).clip(0.01, 1.99).lag(0.3);
	in = LocalIn.ar(2);
	wet = DelayC.ar((voice ! 2) * (1 - freeze) + (in * Select.kr(freeze, [feedback.clip(0, 0.95), 0.999])), 2, dtime);
	wet = LeakDC.ar(LPF.ar(HPF.ar(wet, 90), 4500));
	LocalOut.ar(wet.reverse);

	mix = (voice ! 2) + wet + pad;
	verb = FreeVerb2.ar(mix[0], mix[1], 1, 0.85, 0.5) * reverb;
	Out.ar(out, LeakDC.ar(((mix + verb + (kickSig ! 2)) * amp * 2).tanh));
}).writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

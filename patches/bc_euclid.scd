// bc_euclid: a six-voice synthesized drum machine, every voice its own euclidean loop.
// Original patch, core UGens only (runs on scsynth 3.11); no samples, every drum is
// made from oscillators, noise and resonators.
//
// Rhythm: per voice HITS (0..16) spread as evenly as possible over LEN 16ths (1..16),
//   rotated by ROT, each hit passing a PROB coin (scaled by DENSITY). Different lengths
//   make the voices phase against each other (a 16 against a 12 against a 7 ...).
//   A seventh euclidean pattern (ACC_HITS / ACC_LEN / ACC_ROT) is the ACCENT: drums
//   that land on it play louder and brighter. SWING delays every second 16th,
//   HUMAN adds random velocity.
// Voices (TONE = pitch or brightness, DECAY = length, LEVEL):
//   KICK  sine with a pitch sweep (PUNCH = sweep depth) and a soft click
//   SNARE tuned body plus band-passed noise (SNAP = noise against body)
//   CH/OH closed and open hat from one ring-modulated square + noise source, high-passed;
//         a closed hat chokes the open one; each has its own PAN
//   TOM   pitched sine tom with a falling pitch, or (TOM_TYPE) a CLAP: noise bursts
//   RIM   two resonators struck by one impulse: RIM, WOOD block or METAL (cowbell-like)
// MAIN: amp, tempo (60..180 BPM), swing, drive (saturation of the drum sum), the
//   accent pattern and depth, DENSITY, HUMAN, TUNE (every drum's pitch, +-1 octave),
//   LENGTH (every decay, x0.4..x2.5), CRUSH (sample-rate reduction, off at
//   the far left), REVERB send
//   (snare, clap, tom, rim and hats; the kick stays dry), REV_SIZE, WIDTH.
// Buttons: 1 play, 2 fill (hold: every coin passes and the snare rolls in 16ths,
//   rising), 3 mutate (every voice's rotation jumps somewhere new; play off/on returns
//   to the knobs), 4 drop (hold: kick, snare and tom fall out, hats and rim go on).
// Sends /clk (each 16th) and /note (track 4 = MIDI channel 10, General MIDI drum
//   notes: kick 36, snare 38, closed hat 42, open hat 46, tom 45 / clap 39, rim 37).
//   ext / t_clk follow an external MIDI clock.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count); whole-number knobs round like the screen.
// Compile: sclang bc_euclid.scd <outdir>   (scripts/push-synth.sh does this)
(
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
var ch = { |i, n| (i + 0.5) / n };                          // knob value of choice i of n
var int = { |x, lo, hi| (x - lo) / (hi - lo) };             // knob value of whole number x
// a light reverb (Schroeder: two combs into two allpasses per side), far cheaper than
// FreeVerb2; mono in, stereo out; SIZE sets the decay (0.4..5 s)
var room = { |in, size|
	var x = HPF.ar(OnePole.ar(in, 0.4), 150);
	var c = CombN.ar(x, 0.05, [0.0297, 0.0371, 0.0411, 0.0437], size.linexp(0, 1, 0.4, 5, nil)) * 0.3;
	[c[0] + c[2], c[1] + c[3]].collect { |y, i|
		AllpassN.ar(AllpassN.ar(y, 0.01, [0.0050, 0.0061][i], 0.1), 0.01, [0.0017, 0.0023][i], 0.04)
	}
};
// per voice: [hits, len, rot, prob, tone, decay, level, extra]
var voices = [\kick, \snr, \ch, \oh, \tom, \rim];
var extra = (kick: \punch, snr: \snap, ch: \pan, oh: \pan, tom: \type, rim: \mode);
var vdef = (
	kick: [4, 16, 0, 1.0, 0.45, 0.45, 0.9, 0.5],
	snr: [2, 16, 4, 1.0, 0.45, 0.4, 0.75, 0.55],
	ch: [11, 16, 0, 0.8, 0.5, 0.25, 0.4, 0.62],
	oh: [2, 16, 2, 0.9, 0.45, 0.45, 0.35, 0.4],
	tom: [3, 7, 1, 0.45, 0.4, 0.45, 0.45, ch.(0, 2)],
	rim: [5, 12, 3, 0.7, 0.5, 0.35, 0.4, ch.(0, 3)]
);
var specs = [
	[\amp, 0.5, 0.1], [\tempo, int.(118, 60, 180), 0], [\swing, 0.15, 0], [\drive, 0.25, 0.1],
	[\acc_hits, 5 / 16, 0], [\acc_len, int.(16, 1, 16), 0], [\acc_rot, int.(2, 0, 15), 0], [\accent, 0.5, 0],
	[\density, 0.5, 0], [\human, 0.25, 0], [\tune, 0.5, 0.1], [\length, 0.5, 0.1],
	[\crush, 0, 0.1], [\reverb, 0.3, 0.1], [\rev_size, 0.45, 0.1], [\width, 0.7, 0.1]
] ++ voices.collect { |v| var d = vdef[v]; [
	[(v ++ "_hits").asSymbol, d[0] / 16, 0], [(v ++ "_len").asSymbol, int.(d[1], 1, 16), 0],
	[(v ++ "_rot").asSymbol, int.(d[2], 0, 15), 0], [(v ++ "_prob").asSymbol, d[3], 0],
	[(v ++ "_tone").asSymbol, d[4], 0.05], [(v ++ "_decay").asSymbol, d[5], 0],
	[(v ++ "_level").asSymbol, d[6], 0.05], [(v ++ "_" ++ extra[v]).asSymbol, d[7], 0.05]
] }.flatten(1);
var def;

def = SynthDef(\bc_euclid, { |out = 0, play = 0, fill = 0, drop = 0, t_mutate = 0, ext = 0, t_clk = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var bpm, reset, raw, rate, rawN, clock, tick, step16, mutOn, euclid, accHit, accK, dens, tune, lenK;
	var hum, tr = (), vel = (), g, nz, kick, snr, metal, chh, ohh, tom, clap, rim, dry, verbIn, sig, w, crushR;
	specs.do { |s, i| k[s[0]] = kv[i] };
	g = { |v, n| k[(v ++ "_" ++ n).asSymbol] };

	// clock: internal 16ths, or external (t_clk from MIDI clock in); swing delays every
	// second 16th
	bpm = 60 + (k[\tempo] * 120).round;
	reset = 1 - play;
	raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);   // 16ths per second
	step16 = rate.reciprocal;
	rawN = PulseCount.kr(raw, reset);
	clock = (raw * (rawN % 2)) + TDelay.kr(raw * (1 - (rawN % 2)), k[\swing] * 0.5 * step16);
	tick = PulseCount.kr(clock, reset) - 1;
	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out
	mutOn = PulseCount.kr(t_mutate, reset) > 0;               // play off/on undoes mutate

	// euclidean: HITS (0..16, at most LEN) over LEN, rotated
	euclid = { |hits, len, rot, off = 0|
		var n = 1 + (len * 15).round;
		var kk = (hits * 16).round.min(n);
		((((tick % n) + (rot * 15).round + off) * kk) % n) < kk
	};
	accHit = euclid.(k[\acc_hits], k[\acc_len], k[\acc_rot]);
	accK = k[\accent];
	dens = k[\density] * 2;
	hum = k[\human] * 0.6;
	tune = 2 ** (k[\tune] * 2 - 1);
	lenK = k[\length].linexp(0, 1, 0.4, 2.5, nil);

	voices.do { |v, i|
		var mut = TIRand.kr(0, 15, t_mutate) * mutOn;
		var hit = euclid.(g.(v, \hits), g.(v, \len), g.(v, \rot), mut);
		var pass = max(fill, TRand.kr(0, 1, clock) < (g.(v, \prob) * dens));
		var t = clock * hit * pass;
		if(v == \snr) { t = (t + (clock * fill)).min(1) };     // fill: the snare rolls
		if([\kick, \snr, \tom].includes(v)) { t = t * (1 - drop) };
		tr[v] = t;
		// velocity: accent pattern, fill crescendo (snare), humanize
		vel[v] = Latch.kr((0.7 + (accHit * accK * 0.6)) * (1 - (TRand.kr(0, 1, t) * hum))
			* (if(v == \snr) { 1 - (fill * (1 - ((tick % 16) / 16)) * 0.6) } { 1 }), t) * g.(v, \level);
	};
	// the open hat is choked by the closed one (unless both strike together)
	tr[\ch] = tr[\ch] * (1 - tr[\oh]);

	// MIDI notes out on track 4 (channel 10)
	voices.do { |v, i|
		var gm = if(v == \tom) { Select.kr(pick.(g.(\tom, \type), 2), [45, 39]) } { [36, 38, 42, 46, 0, 37][i] };
		SendReply.kr(tr[v], '/note', [3, gm, 0, 0, 1, 0.1, (vel[v] * 120).clip(1, 127)]);
	};

	nz = WhiteNoise.ar;

	// KICK: sine, pitch falling from (1 + PUNCH * 6) x to the tone, soft click on top
	kick = {
		var t = tr[\kick], f = g.(\kick, \tone).linexp(0, 1, 32, 85, nil) * tune;
		var penv = EnvGen.ar(Env.perc(0.0005, 0.05, 1, -6), t);
		var aenv = EnvGen.ar(Env.perc(0.001, g.(\kick, \decay).linexp(0, 1, 0.12, 1.2, nil) * lenK, 1, -5), t);
		var body = SinOsc.ar(f * (1 + (penv * g.(\kick, \punch) * 6)), 0.5pi);
		((body * aenv * 1.6).tanh + (penv.squared * nz * 0.08)) * vel[\kick]
	}.value;

	// SNARE: a tuned body and band-passed noise; SNAP shifts the balance to the noise
	snr = {
		var t = tr[\snr], tone = g.(\snr, \tone), snap = g.(\snr, \snap);
		var dec = g.(\snr, \decay).linexp(0, 1, 0.06, 0.5, nil) * lenK;
		var f = tone.linexp(0, 1, 140, 320, nil) * tune;
		var benv = EnvGen.ar(Env.perc(0.001, dec * 0.6, 1, -6), t);
		var nenv = EnvGen.ar(Env.perc(0.001, dec, 1, -4), t);
		var body = SinOsc.ar(f * (1 + (benv.squared * 0.5))) * benv * (1.2 - snap);
		var noise = BPF.ar(nz, (tone.linexp(0, 1, 1200, 6000, nil) * tune).min(15000), 1.2) * nenv * (snap * 2.2);
		(body + noise) * vel[\snr]
	}.value;

	// HATS: ring-modulated squares plus noise, high-passed per hat
	metal = (Pulse.ar(311 * tune) * Pulse.ar(529 * tune) * 0.5) + (Pulse.ar(819 * tune, 0.5, 0.25)) + (nz * 0.7);
	chh = {
		var t = tr[\ch];
		var env = EnvGen.ar(Env.perc(0.0005, g.(\ch, \decay).linexp(0, 1, 0.02, 0.25, nil) * lenK, 1, -6), t);
		HPF.ar(metal, (g.(\ch, \tone).linexp(0, 1, 3000, 12000, nil) * tune).clip(1000, 16000)) * env * vel[\ch]
	}.value;
	ohh = {
		var t = tr[\oh];
		var choke = 1 - Lag.kr(SetResetFF.kr(tr[\ch], t), 0.01);
		var env = EnvGen.ar(Env.perc(0.001, g.(\oh, \decay).linexp(0, 1, 0.1, 1.2, nil) * lenK, 1, -4), t);
		HPF.ar(metal, (g.(\oh, \tone).linexp(0, 1, 2500, 10000, nil) * tune).clip(1000, 16000)) * env * (choke * 0.8) * vel[\oh]
	}.value;

	// TOM: sine with a falling pitch; CLAP: three quick noise bursts and a tail
	#tom, clap = {
		var t = tr[\tom], tone = g.(\tom, \tone), isClap = pick.(g.(\tom, \type), 2);
		var dec = g.(\tom, \decay).linexp(0, 1, 0.08, 0.9, nil) * lenK;
		var tt = t * (1 - isClap), ct = t * isClap;
		var f = tone.linexp(0, 1, 70, 330, nil) * tune;
		var tenv = EnvGen.ar(Env.perc(0.001, dec, 1, -4), tt);
		var tsig = SinOsc.ar(f * (1 + (EnvGen.ar(Env.perc(0.001, 0.1), tt) * 0.6))) * tenv;
		var cenv = EnvGen.ar(Env([0, 1, 0.15, 1, 0.15, 1, 0], [0.0005, 0.009, 0.0005, 0.009, 0.0005, dec * 0.5], -4), ct);
		var csig = BPF.ar(nz, (tone.linexp(0, 1, 700, 2400, nil) * tune).min(15000), 0.7) * cenv * 2;
		[tsig * vel[\tom], csig * vel[\tom]]
	}.value;

	// RIM: one impulse into two resonators; RIM_MODE picks the ratio and register
	rim = {
		var t = tr[\rim], mode = pick.(g.(\rim, \mode), 3);
		var f = Select.kr(mode, [1700, 850, 560]) * g.(\rim, \tone).linexp(0, 1, 0.6, 1.6, nil) * tune;
		var ratio = Select.kr(mode, [2.14, 2.76, 1.48]);
		var dec = g.(\rim, \decay).linexp(0, 1, 0.02, 0.4, nil) * lenK * Select.kr(mode, [0.5, 1, 1.5]);
		var imp = Trig1.ar(K2A.ar(t), SampleDur.ir);
		var r = Ringz.ar(imp, [f, f * ratio], [dec, dec * 0.6]).sum;
		(r * 0.5).tanh * vel[\rim]
	}.value;

	// mix: kick and snare centre, the rest spread by WIDTH
	w = k[\width];
	dry = Pan2.ar(kick + snr, 0)
		+ Pan2.ar(chh, (g.(\ch, \pan) * 2 - 1) * w)
		+ Pan2.ar(ohh, (g.(\oh, \pan) * 2 - 1) * w)
		+ Pan2.ar(tom + clap, 0.3 * w)
		+ Pan2.ar(rim, -0.45 * w);
	dry = (dry * k[\drive].linexp(0, 1, 0.8, 6, nil)).tanh * k[\drive].linexp(0, 1, 1, 0.4, nil);
	// CRUSH: hold every sample for 1 / (24 kHz .. 2 kHz); off at the far left
	crushR = k[\crush].linexp(0, 1, 24000, 2000, nil);
	dry = Select.ar(k[\crush] > 0.02, [dry, Latch.ar(dry, Impulse.ar(crushR))]);
	verbIn = snr + (clap * 1.2) + tom + (rim * 1.2) + ((chh + ohh) * 0.5);
	sig = dry + (room.(verbIn, k[\rev_size]) * k[\reverb]);
	// a 25 Hz high-pass keeps DC out
	Out.ar(out, (HPF.ar(sig, 25) * (k[\amp] * 1.2)).tanh);
});
("bc_euclid: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

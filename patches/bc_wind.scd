// bc_wind: a noise landscape of wind, ocean waves, rain and a distant rumble, each a
// layer with its own level and character, plus WHISTLE: the wind singing through
// narrow resonances tuned to pitches of the current tuning (the @tuning lines in
// bc_wind.map; default JUST, root C4). Original patch, core UGens only (scsynth 3.11).
//
// GUSTS: one slow random gust curve (GUST_RATE) swells the wind, moves its tone, and
//   (by RAIN_GUST and WH_GUST) the rain and the whistles; GUSTS = how strong.
// WIND: pink noise through a resonant low-pass per side; WIND_TONE = its centre,
//   WIND_Q = from a soft rush to a howl, WIND_MOVE = how far gusts sweep the tone,
//   WIND_SPREAD = how different the two sides are.
// WAVES: each side its own swell that rises, breaks and drains away, one wave every
//   WAVE_PERIOD seconds (WAVE_RAND varies it); WAVE_TONE = how bright the break,
//   WAVE_SIZE = the break over the calm, WAVE_FOAM = the hiss of the backwash.
// RAIN: drops (random impulses ringing at a random pitch around RAIN_SIZE: small,
//   high drops .. big, low ones, each at a random place in stereo) at RAIN_DENS, over a
//   hiss bed (RAIN_BED: louder and darker).
// RUMBLE: brown noise far below (RUMBLE_TONE), slowly moving (RUMBLE_MOVE), and thunder
//   rolls: button 2, or by themselves (THUNDER_RATE = how often, THUNDER_LEN how long).
// WHISTLE: up to 3 voices (VOICES); every SING_TIME seconds (at random) a voice moves to
//   another of the 8 pitches w1..w8 (REST = that voice falls silent for a while), gliding
//   (GLIDE). WHISTLE_Q = breathy .. pure (at the top almost a sine), FLUTTER = a fast
//   unsteady flutter of each voice's breath, WH_SPREAD
//   spreads the voices in stereo. The screen frames the pitch voice 1 sings.
// Buttons: 1 play (fades in / out over FADE), 2 thunder (a roll now), 3 storm (hold:
//   stronger gusts, more wind and rain, bigger waves; it calms down when released),
//   4 wave (a big wave breaks now).
// CPU: three noise generators shared by every layer, 8 filters (plus a few cheap
//   one-pole filters), one mono
//   reverb; the gusts, waves, envelopes and pitches run at control rate.
// Knobs that pick from a list split the knob range evenly, like the screen's labels:
//   index = floor(value * count).
// Compile: sclang bc_wind.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_wind.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_wind.map").split($\n)
	.select { |l| l.beginsWith("@") }
	.collect { |l| l.split($ ).reject(_.isEmpty) };
var get = { |key, default| var e = cfg.detect { |d| d[0] == ("@" ++ key) }; if(e.notNil) { e[1].asFloat } { default } };
var root = get.("root", 60), octaves = get.("octaves", 3).asInteger;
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
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
var intV = { |n, lo, hi| (n - lo) / (hi - lo) };              // value of a :lo..hi knob
// default whistle pitches, JUST steps from C4: harmonics of a C (bottle-like)
var justN = 12 * octaves;
var stepV = { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
var whDegs = [7, 12, 16, 19, 22, 24, 26, 28];                 // G4 C5 E5 G5 Bb5 C6 D6 E6
var nW = 3;
// knob controls: [name, default, lag]; lag 0 for steps and choices
var specs = [
	[\amp, 0.5, 0.1], [\tuning, (justIdx + 0.5) / scales.size, 0], [\gusts, 0.55, 0.2], [\gust_rate, 0.4, 0.1],
	[\wind, 0.6, 0.2], [\waves, 0.5, 0.2], [\rain, 0.3, 0.2], [\rumble, 0.3, 0.2],
	[\whistle, 0.4, 0.2], [\wave_period, 0.5, 0.5], [\wind_tone, 0.45, 0.3], [\width, 0.8, 0.2],
	[\sing_time, 0.55, 0], [\whistle_q, 0.6, 0.1], [\reverb, 0.3, 0.1], [\fade, 0.5, 0],
	[\wind_q, 0.3, 0.1], [\wind_move, 0.5, 0.1], [\wind_spread, 0.5, 0.1], [\wind_low, 0.3, 0.1],
	[\wave_tone, 0.5, 0.1], [\wave_size, 0.6, 0.1], [\wave_rand, 0.4, 0.1], [\wave_foam, 0.4, 0.1],
	[\rain_dens, 0.5, 0.1], [\rain_size, 0.4, 0.1], [\rain_bed, 0.4, 0.1], [\rain_gust, 0.3, 0.1],
	[\rumble_tone, 0.4, 0.2], [\rumble_move, 0.5, 0.1], [\thunder_rate, 0.15, 0], [\thunder_len, 0.5, 0],
	[\voices, intV.(3, 1, 3), 0], [\flutter, 0.3, 0.1], [\wh_gust, 0.6, 0.1], [\glide, 0.4, 0],
	[\wh_spread, 0.6, 0.1], [\wh_move, 0.4, 0.1], [\rev_size, 0.8, 0.1], [\rev_damp, 0.6, 0.1]
] ++ 8.collect { |i| [("w" ++ (i + 1)).asSymbol, stepV.(whDegs[i]), 0] };
var def;

def = SynthDef(\bc_wind, { |out = 0, play = 0, storm = 0, t_thunder = 0, t_wave = 0|
	var k = ();
	var kv = LagControl.names(specs.collect(_[0])).kr(specs.collect(_[1]), specs.collect(_[2]));
	var pal, tab, sIdx, len, isFree, nn, nnK, nnB, nnM1, freeK, freeB, base, decode, playEnv;
	var stm, gust, gAmt, pink, white, brown, hiss, wind, waves, rain, rumble, whistle, sig, verb;
	var sp, wvl, hpc;
	specs.do { |s, i| k[s[0]] = kv[i] };
	// one-pole coefficient for a corner frequency (OnePole: low-pass; x - OnePole(x): high-pass)
	hpc = { |fc| (-2pi * fc * SampleDur.ir).exp };
	pal = 8.collect { |i| k[("w" ++ (i + 1)).asSymbol] };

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
	decode = { |v|                                               // -> midi note
		var dd = v.madd(nnK, nnB).floor.clip(0, nnM1);           // the screen's clamp
		Select.kr(isFree, [BufRd.kr(1, tab, base + dd, 0, 1), v.madd(freeK, freeB)]).madd(0.01, root)
	};

	playEnv = Lag3UD.kr(play, *(k[\fade].linexp(0, 1, 0.5, 30, nil) * [0.5, 0.7])).squared;
	stm = Lag3UD.kr(storm, 3, 8);

	// gusts: one slow curve 0..1 for the whole landscape; storm makes them stronger
	gust = ((LFNoise2.kr(k[\gust_rate].linexp(0, 1, 0.02, 1, nil) * (1 + stm))
		+ (LFNoise1.kr(k[\gust_rate].linexp(0, 1, 0.06, 3, nil)) * 0.25)) * 0.6 + 0.5).clip(0, 1);
	gAmt = (k[\gusts] + (stm * 0.4)).min(1);
	gust = 1 - gAmt + (gAmt * 1.7 * gust.squared);               // 1 = calm level

	// shared noise
	// one generator per colour; the right side hears it 31 / 14 ms later (decorrelated,
	// cheaper than a second generator)
	pink = PinkNoise.ar;
	pink = [pink, DelayN.ar(pink, 0.04, 0.031)];
	white = WhiteNoise.ar;
	white = [white, DelayN.ar(white, 0.02, 0.0137)];
	brown = BrownNoise.ar;
	// one-pole high-pass of white noise: the rain bed and the foam
	hiss = white - OnePole.ar(white, hpc.(k[\rain_bed].linlin(0, 1, 6000, 1500, nil)));

	// wind: a resonant low-pass per side, its tone swept by the gusts
	wind = {
		var c = k[\wind_tone].linexp(0, 1, 150, 4000, nil) * (2 ** ((gust - 1) * k[\wind_move] * 1.2));
		var s = k[\wind_spread];
		var cs = [0, 1].collect { |i| c * (2 ** (LFNoise2.kr(0.13 + (i * 0.05)) * s * 0.8)) };
		var rq = k[\wind_q].linexp(0, 1, 1.2, 0.04, nil);
		var w = RLPF.ar(pink, cs.clip(40, 12000), rq, rq.sqrt.max(0.3));
		w = w - OnePole.ar(w, hpc.(k[\wind_low].linexp(0, 1, 20, 400, nil)));
		w * (k[\wind].squared * gust * (1 + (stm * 0.6)) * 2.4)
	}.value;

	// waves: each side a swell that rises (30 %), breaks and drains away
	wvl = EnvGen.kr(Env([0, 1, 0], [2, 6], [3, -3]), t_wave);    // button 4: a big wave
	waves = [0, 1].collect { |i|
		var p = k[\wave_period].linexp(0, 1, 3, 20, nil) * [1, 1.21][i];
		var f = (1 / p) * (1 + (LFNoise1.kr(0.07 + (i * 0.03)) * k[\wave_rand] * 0.6));
		var ph = LFSaw.kr(f, [0, 1.1][i]) * 0.5 + 0.5;
		var e = min((ph / 0.3).clip(0, 1) ** 3, ((1 - ph) / 0.7).clip(0, 1) ** 2);
		var size = (k[\wave_size] + (stm * 0.3)).min(1);
		var env = max(e * size + (1 - size) * 0.3, wvl);
		// the break brightens: from a dark one-pole low-pass towards the full noise
		var dark = OnePole.ar(pink[i], hpc.(250));
		var body = dark + ((pink[i] - dark) * (env.squared * k[\wave_tone]).min(1));
		(body * env) + (hiss[i] * (e * (1 - e) * 4).max(wvl * 0.5) * k[\wave_foam] * 0.5)
	} * (k[\waves].squared * 6);

	// rain: drops ringing at random pitches, over a hiss bed
	rain = {
		var g = 1 - k[\rain_gust] + (k[\rain_gust] * gust);
		var dens = k[\rain_dens].linexp(0, 1, 5, 400, nil) * g * (1 + (stm * 2));
		// one stream of drops: a new random pitch and stereo place about 80 times a second
		var fr = k[\rain_size].linexp(0, 1, 9000, 1200, nil) * (2 ** (LFNoise0.kr(80) * 0.8));
		var pan = LFNoise0.kr(97) * 0.5 + 0.5;
		var drops = Ringz.ar(Dust2.ar(dens * 1.4), fr.min(16000), 0.004 + (k[\rain_size] * 0.012));
		(drops * [pan.sqrt, (1 - pan).sqrt] * 0.65) + (hiss * k[\rain_bed] * g * 1.5)
	}.value * (k[\rain].squared * (1 + stm));

	// rumble: far-away low noise, slowly moving; thunder rolls on button 2 or by chance
	rumble = {
		var tl = k[\thunder_len].linexp(0, 1, 2, 15, nil);
		var tt = t_thunder + Dust.kr(k[\thunder_rate].squared * 0.1 * (1 + (stm * 3)));
		var th = EnvGen.kr(Env([0, 1, 0.5, 0.8, 0], [0.15, 0.5, 0.6, 1] * [1, 1, 1, tl], [2, -2, 1, -4]), tt);
		var mv = LFNoise2.kr(0.08).range(1 - k[\rumble_move], 1);
		// static filters (cheap): thunder mixes in a brighter band instead of sweeping them
		var lo = LPF.ar(brown, k[\rumble_tone].linexp(0, 1, 30, 200, nil));
		var hi = OnePole.ar(brown, hpc.(k[\rumble_tone].linexp(0, 1, 120, 800, nil)));
		((lo * (mv + (th * 3))) + (hi * th * 0.5)) * 0.9
	}.value * k[\rumble].squared;

	// whistle: narrow band-passes on the noise, tuned to w1..w8
	whistle = {
		var nv = (k[\voices] * 2).round + 1;
		var st = k[\sing_time].linexp(0, 1, 0.5, 30, nil);
		var gl = k[\glide].linexp(0, 1, 0.02, 4, nil);
		var rq = k[\whistle_q].linexp(0, 1, 0.08, 0.002, nil);
		var wg = 1 - k[\wh_gust] + (k[\wh_gust] * gust);
		var l = 0, r = 0;
		nW.do { |i|
			var tr = Dust.kr(1 / st) + Impulse.kr(0);
			var slot = TIRand.kr(0, 7, tr);
			var v = Select.kr(slot, pal);
			var ok = Latch.kr((v >= restT) * (v <= tieT), tr);
			var f = Latch.kr(decode.(v), tr * (v >= restT) * (v <= tieT)).lag(gl).midicps.clip(150, 12000);
			var a = Lag3.kr(ok * (i < nv), 0.6 + (gl * 0.5))
				* LFNoise2.kr(0.11 + (i * 0.05)).range(1 - k[\wh_move], 1) * wg
				* LFNoise2.kr(7 + (i * 2.3)).range(1 - k[\flutter].squared, 1);
			// a white-noise band of width rq * f carries about sqrt(2 rq f / sr): make it up
			var makeup = (SampleRate.ir / (2 * rq * f)).sqrt * 0.05;
			var x = BPF.ar(white[i % 2], f, rq) * makeup;
			var pan = [0, -1, 1][i] * k[\wh_spread];
			if(i == 0) { SendReply.kr(Changed.kr(slot) * ok + Impulse.kr(0), '/step', slot) };
			x = x * a;
			l = l + (x * (1 - pan).sqrt);
			r = r + (x * (1 + pan).sqrt);
		};
		[l, r] * (k[\whistle].squared * 1.5)
	}.value;

	sig = wind + waves + rain + rumble + whistle;
	sp = k[\width] * 0.5 + 0.5;                                   // WIDTH folds L/R
	sig = [(sig[0] * sp) + (sig[1] * (1 - sp)), (sig[1] * sp) + (sig[0] * (1 - sp))];
	// reverb: one mono FreeVerb (half the cost of FreeVerb2), widened by an all-pass on the right
	verb = FreeVerb.ar(sig.sum * 0.5, 1, k[\rev_size], k[\rev_damp]);
	verb = [verb, AllpassN.ar(verb, 0.05, 0.0213, 0.6)] * (k[\reverb] * 1.4);
	sig = sig + verb;
	sig = sig - OnePole.ar(sig, hpc.(20));                        // DC and sub-sonics out
	Out.ar(out, (sig * (k[\amp] * playEnv * 1.2)).tanh);
});
("bc_wind: % UGens, % controls".format(def.children.size, def.allControlNames.size)).postln;
def.writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

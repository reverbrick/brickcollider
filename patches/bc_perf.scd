// bc_perf: a palette of 16 notes, played by index and permuted.
// Indexed sequencing in the spirit of the ER-101 (as Caterina Barbieri uses it): you
// define a small palette of pitches once, then the tracks call palette entries by their
// index and reorder them: stride walks, permutations, ping-pong, accumulation (1, 1 2,
// 1 2 3 ...). Each track's index cycle runs against its own euclidean rhythm loop, so
// the same few notes keep phasing into new orders.
//
// TUNING (page 1): the palette's pitch table, from the @tuning lines in bc_perf.map:
//   12TET, JUST, HARM (harmonics 8-15), SLENDRO, PELOG, BP (Bohlen-Pierce), FREE.
// PALETTE (page 2): p1..p16, each a step of the tuning over three periods; far
//   left = REST (silence: cuts the note), far right = TIE (no new note: the previous one
//   holds through this step). A plain note sounds for one track step, then releases.
//   The screen shows the note names and frames the slot the lead is playing.
// SEQUENCE (page 3): s1..s16, each step names a palette slot (1-16), or REST / TIE.
//   The screen shows the slot and its note (3:D#3+16) and frames the lead's step.
//   Edit a palette slot to re-pitch every step that uses it; edit a step to change one.
// Per track, every note the rhythm lets through advances the track's index counter,
// which picks a position in its SOURCE: PAL (the palette slots) or SEQ (the sequence):
//   SHAPE    FWD, PING (ping-pong), ACC (accumulate 1, 1 2, 1 2 3 ...), RAND
//   SIZE     how many positions the track uses (1..16), starting at FROM
//   STRIDE   walk them by 1..15 (a stride coprime to SIZE visits every position)
//   PERM     one of 8 fixed permutations of the positions (0 = in order)
//   DRIFT    at the end of each index cycle, chance to move on to the next permutation
//   So a written sequence can be reordered by the same rules as the palette.
// Rhythm per track: euclidean HITS over LEN steps, rotated by ROT, at 1/DIV of the 16th
//   clock, each hit passing a PROB coin (x global DENSITY).
// Tracks: BASS (saw + sub), LEAD (the original bc_perf voice: detuned saws, resonant
//   filter, free-time ping-pong delay), BELL (FM), PERC (slot picks kick/hat/snare/hat).
//   SOUND: TONE, DECAY, HOLD (level a tie holds at), RELEASE. MIX: LEVEL, SEND (delay),
//   OCTAVE -2..+2, PAN. The lead starts as the old arpeggio: sequence steps 1-8.
// Pages (bc_perf.map, @page): MAIN PALETTE SEQUENCE RHYTHM INDEX MOTION SOUND MIX.
// Knobs that pick from a list (SHAPE, DIV, SOURCE, FM) split the knob range evenly,
//   exactly like the screen's labels: index = floor(value * count).
// Buttons: 1 play, 2 freeze the delay loop, 3 mutate (every track jumps to another
//   permutation), 4 fill (hold: every hit passes and ratchets).
// Compile: sclang bc_perf.scd <outdir>   (scripts/push-synth.sh does this)
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_perf.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_perf.map").split($\n)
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
// one table row per tuning: the cents of every step over all the periods (FREE: none),
// so a voice decodes its pitch with one BufRd instead of a graph per tuning
var rows = scales.collect { |sc| var l = sc[0].size; (l * octaves).collect { |d| (sc[1] * (d div: l)) + sc[0][d % l] } };
var rowLen = rows.collect(_.size).maxItem.max(1);
var table = rows.collect { |r| r ++ (0 ! (rowLen - r.size)) }.flat;
var rowSizes = rows.collect(_.size);
// default palette: steps of JUST (12 per octave) over three octaves; slots 1-5 = the old
// arpeggio C Eb G Bb C, now in just intonation (6/5, 3/2, 9/5, 2/1)
var justN = 12 * octaves;
var palDegs = [0, 3, 7, 10, 12, 15, 19, 22, 24, 14, 17, 21, 2, 5, 9, 26];
var palInit = palDegs.collect { |d| restT + ((d + 0.5) / justN * (tieT - restT)) };
// default sequence (slots, 0-based): steps 1-8 = the old arpeggio over slots 1-5
var seqSlots = [0, 1, 2, 3, 4, 3, 2, 1, 0, 2, 4, 6, 5, 3, 1, 7];
var seqInit = seqSlots.collect { |i| restT + ((i + 0.5) / 16 * (tieT - restT)) };
// gate per position: R4 R3 R2 (ratchets in one step), S M L XL (1/4, 1/2, 1, 2 steps); default L
var gateLabels = 7, gateInit = (5 + 0.5) / 7;
// a knob that picks one of n choices: the same arithmetic as the screen
var pick = { |v, n| (v * n).floor.clip(0, n - 1) };
// 8 permutations for every size 1..16: perm 0 is in order, 1-7 fixed shuffles
var perms = {
	thisThread.randSeed = 101;
	8.collect { |p| (1..16).collect { |k| var o = (0..k - 1); if(p > 0) { o = o.scramble }; o ++ (0 ! (16 - k)) } }.flat
}.value;
var tracks = [\bass, \lead, \bell, \perc];
// release knob: linexp 0.02..2 s; 0.3 = 0.08 s, 0.35 = 0.1 s, 0.69 = 0.5 s
var defaults = (
	bass: (hits: 0.31, len: 1.0, rot: 0.0, div: 0.0, size: 0.133, from: 0.0, stride: 0.0, perm: 0.0,
		shape: 0.0, src: 0.0, prob: 0.85, drift: 0.2, tone: 0.3, decay: 0.3, hold: 0.5, release: 0.3,
		level: 0.5, send: 0.1, octave: 0.25, pan: 0.5,
		chord: 0.0, spread: 0.33, follow: 0.0, bdest: 0.0),
	// every 8th note through sequence steps 1-8 = the old arpeggio; decay 0.44 = the old 0.25 s
	lead: (hits: 1.0, len: 0.467, rot: 0.0, div: 0.2, size: 0.467, from: 0.0, stride: 0.0, perm: 0.0,
		shape: 0.0, src: 1.0, prob: 1.0, drift: 0.1, tone: 0.0, decay: 0.44, hold: 0.4, release: 0.35,
		level: 1.0, send: 1.0, octave: 0.5, pan: 0.5,
		chord: 0.0, spread: 0.33, follow: 0.0, bdest: 0.2),
	bell: (hits: 0.4, len: 0.6, rot: 0.3, div: 0.4, size: 0.467, from: 0.267, stride: 0.143, perm: 0.0,
		shape: 0.6, src: 0.0, prob: 0.6, drift: 0.3, tone: 0.4, decay: 0.5, hold: 0.35, release: 0.69,
		level: 0.35, send: 0.6, octave: 0.75, pan: 0.725,
		chord: 0.0, spread: 0.33, follow: 0.0, bdest: 0.0),
	// perc: HOLD = snare snap, RELEASE = hat length
	perc: (hits: 0.5, len: 1.0, rot: 0.0, div: 0.0, size: 0.2, from: 0.0, stride: 0.0, perm: 0.0,
		shape: 0.0, src: 0.0, prob: 0.9, drift: 0.1, tone: 0.5, decay: 0.4, hold: 0.5, release: 0.4,
		level: 0.5, send: 0.05, octave: 0.5, pan: 0.5,
		chord: 0.0, spread: 0.33, follow: 0.0, bdest: 0.2)
);

// the page knobs: palette, sequence, step B, gates, then every track's controls
var keys = [\hits, \len, \rot, \div, \size, \from, \stride, \perm, \shape, \src, \prob, \drift,
	\tone, \decay, \hold, \release, \level, \send, \octave, \pan, \chord, \spread, \follow, \bdest];
var cNames = ["p", "s", "b", "g"].collect { |x| 16.collect { |i| (x ++ (i + 1)).asSymbol } }.flat
	++ tracks.collect { |t| keys.collect { |k| (t ++ "_" ++ k).asSymbol } }.flat;
var cInit = palInit ++ seqInit ++ (0.5 ! 16) ++ (gateInit ! 16)
	++ tracks.collect { |t| keys.collect { |k| defaults[t][k] } }.flat;

SynthDef(\bc_perf, { |out = 0, amp = 0.2, play = 0, freeze = 0, fill = 0, t_mutate = 0,
	filter = 0.5, resonance = 0.2, delay = 0.3, feedback = 0.4,
	tempo = 0.545, tuning = 0.214, width = 0.7,
	density = 0.5, drift = 0.3, swing = 0.0, reverb = 0.1,
	detune = 0.25, sub = 0.0, glide = 0.0, fm = 0.25,
	proc = 0.0, ptime = 0.2, pshape = 0.0, pdepth = 1.0,
	ext = 0, t_clk = 0|

	// every page knob in one Control: one UGen with ~160 outputs instead of ~160 UGens
	var cOut = Control.names(cNames).kr(cInit);
	var cv = IdentityDictionary.newFrom([cNames, cOut].flop.flatten(1));
	var pal = cOut.copyRange(0, 15), seq = cOut.copyRange(16, 31);
	var stepB = cOut.copyRange(32, 47), gates = cOut.copyRange(48, 63);
	var bpm = tempo.linlin(0, 1, 60, 170).lag(0.1);
	var reset = 1 - play;                                     // play on: everything restarts
	// clock: internal, or external 16ths (t_clk, sent by bcknobs from MIDI clock in)
	var raw = Select.kr(ext, [Impulse.kr(bpm / 15), t_clk]) * play;
	var rate = Select.kr(ext, [bpm / 15, 1 / Timer.kr(raw).clip(0.03, 2)]);  // 16ths per second
	var rawN = PulseCount.kr(raw, reset);
	// swing: every second 16th comes late, up to half a step
	var clock = (raw * (rawN % 2)) + TDelay.kr(raw * (1 - (rawN % 2)), swing * 0.5 / rate);
	var tick = PulseCount.kr(clock, reset) - 1;              // 0, 1, 2 ... at each 16th
	var sIdx = (tuning * scales.size).floor.clip(0, scales.size - 1);
	var permBuf = LocalBuf.newFrom(perms);
	var mutN = PulseCount.kr(t_mutate);
	// process: a slow arc over PTIME minutes (from play on) that grows, densifies or permutes
	var pmode = pick.(proc, 5);                               // OFF GROW DENSE PERM ALL
	var ph = Sweep.kr(play, 1 / ((1 + (ptime * 29).round) * 60));
	var parc = Select.kr(pick.(pshape, 3), [1 - ((ph.frac * 2) - 1).abs, ph.clip(0, 1), ph.frac]) * pdepth;
	var pon = { |m| ((pmode - m).abs < 0.5) + ((pmode - 4).abs < 0.5) };   // this mode or ALL
	var dens = density + (pon.(2) * parc * (1 - density));
	var prev = LocalIn.kr(4);                                 // every track's slot, one block ago
	var slots = Array.newClear(4);
	var mix = Silent.ar ! 2, send = Silent.ar ! 2;
	var wet, in, verb;
	// palette value -> cents above the root in the current tuning (FREE: continuous)
	var tuneBuf = LocalBuf.newFrom(table);
	var nnK = Select.kr(sIdx, rowSizes);
	var decode = { |v|
		var norm = (v - restT) / (tieT - restT);
		var dd = (norm * nnK).floor.clip(0, (nnK - 1).max(0));
		Select.kr(nnK < 1, [BufRd.kr(1, tuneBuf, (sIdx * rowLen) + dd, 0, 1), norm * octaves * 1200])
	};

	SendReply.kr(raw, '/clk', play);                          // bcknobs: MIDI clock out

	tracks.do { |t, ti|
		var d = defaults[t];
		var ctl = { |key| cv[(t ++ "_" ++ key).asSymbol] };
		var hits = ctl.(\hits), len = ctl.(\len), rot = ctl.(\rot), div = ctl.(\div);
		var size = ctl.(\size), from = ctl.(\from), stride = ctl.(\stride), perm = ctl.(\perm);
		var shape = ctl.(\shape), src = ctl.(\src), prob = ctl.(\prob), tdrift = ctl.(\drift);
		var tone = ctl.(\tone), decay = ctl.(\decay), hold = ctl.(\hold), release = ctl.(\release);
		var level = ctl.(\level), tsend = ctl.(\send), octave = ctl.(\octave), pan = ctl.(\pan);
		var chord = ctl.(\chord), spread = ctl.(\spread), follow = ctl.(\follow), bdest = ctl.(\bdest);
		var rel = release.linexp(0, 1, 0.02, 2.0);

		// rhythm: euclidean k of n, rotated, clock-divided, through a coin
		var n = 1 + (len * 15).round;
		var k = (hits * n).round;
		var r = (rot * 15).round;
		var dv = Select.kr(pick.(div, 6), [1, 2, 3, 4, 6, 8]);
		var stepDur = dv / rate;
		var tclk = clock * ((tick % dv) < 1);
		var pos = (tick / dv).floor % n;
		var hit = (((pos + r) * k) % n) < k;
		var pass = max(fill, TRand.kr(0, 1, tclk) < (prob * dens * 2));
		var go = tclk * hit * pass;                           // this track plays its next index

		// index: count notes, shape the count, stride and permute inside the subset
		var sz0 = 1 + (size * 15).round;
		var sz = (sz0 + (pon.(1) * (parc * (16 - sz0)).round)).clip(1, 16);   // process GROW
		var c = PulseCount.kr(go, reset) - 1;
		var shp = pick.(shape, 4);
		var ppLen = max(2 * sz - 2, 1), acLen = sz * (sz + 1) / 2;
		var cyc = Select.kr(shp, [sz, ppLen, acLen, sz]);
		var m = c.max(0) % cyc;
		var row = ((((8 * m) + 1).sqrt - 1) / 2).floor;       // accumulate: 0 | 0 1 | 0 1 2 ...
		var q = Select.kr(shp, [
			m,
			Select.kr(m < sz, [ppLen - m, m]),
			m - (row * (row + 1) / 2),
			TIRand.kr(0, 15, go) % sz
		]).clip(0, 15);
		var s = 1 + (stride * 14).round;
		var w = (q * s) % sz;
		var wrap = go * (m < 1) * (c > 0);
		var evo = PulseCount.kr(wrap * (TRand.kr(0, 1, wrap) < (tdrift * drift * 2)));
		var pwalk = (pon.(3) * parc * 8).floor;                // process PERM
		var pSel = ((perm * 7).round + evo + pwalk + (mutN * (ti * 2 + 3))) % 8;
		// FOLLOW: shift FROM by another track's current slot (interlocking transposition)
		var fsel = pick.(follow, 5);                           // OFF BASS LEAD BELL PERC
		var fshift = Select.kr(fsel, [0] ++ prev.asArray);
		var where = (BufRd.kr(1, permBuf, (pSel * 16 + (sz - 1)) * 16 + w, 0, 1) + (from * 15).round + fshift) % 16;

		// SEQ: the sequence step at `where` names a palette slot (or REST / TIE);
		// PAL: `where` is the palette slot
		var useSeq = pick.(src, 2);
		var sv = Select.kr(where, seq);
		var sRest = useSeq * (sv < restT), sTie = useSeq * (sv > tieT) * (1 - sRest);
		var sSlot = pick.((sv - restT) / (tieT - restT), 16);
		var slot = Select.kr(useSeq, [where, sSlot]);

		// palette entry -> note, REST, or TIE
		var v = Select.kr(slot, pal);
		var pRest = v < restT, pTie = v > tieT;
		var isRest = max(sRest, pRest * (1 - sTie));
		var isTie = max(sTie, pTie) * (1 - isRest);
		var isNote = (1 - isRest) * (1 - isTie);
		var octs = 12 * ((octave * 4).round - 2);
		var trig = go * isNote;

		// gate per position: ratchets subdivide the step, S..XL set how long the note sounds
		var gi = pick.(Select.kr(where, gates), gateLabels);
		var rn = Latch.kr(Select.kr(gi, [4, 3, 2, 1, 1, 1, 1]), trig);
		var glen = Select.kr(gi, [0.5 / 4, 0.5 / 3, 0.5 / 2, 0.25, 0.5, 1.0, 2.0]) * stepDur;
		var rph = Sweep.kr(trig, rn / stepDur);
		var sub = Changed.kr(rph.floor) * (rph >= 1) * (rph < rn) * (rn > 1);
		var rat = TDelay.kr(trig * fill, stepDur * 0.5);       // fill: ratchet a second hit
		var trg = (trig + sub + rat).clip(0, 1);
		// gate: a note opens it for its length, a TIE extends it (the previous note holds),
		// a REST cuts it
		var timer = EnvGen.kr(Env([0, 1, 1, 0], [0, 1, 0]), trg + (go * isTie), timeScale: glen);
		var cut = SetResetFF.kr(go * isRest, trg + (go * isTie));
		var gate = timer * (1 - cut) * (1 - trg);             // a new note dips one block: retrigger

		// STEP B: the value at this position, routed by BDEST: OFF ACC TONE DECAY SEND PAN
		var bd = pick.(bdest, 6);
		var bv = Latch.kr(Select.kr(where, stepB) - 0.5, trig);
		var isB = { |i| (bd - i).abs < 0.5 };
		var accent = (1 + (bv * 1.6 * isB.(1))).max(0);
		var toneB = (tone + (bv * isB.(2))).clip(0, 1);
		var decayB = (decay + (bv * isB.(3))).clip(0, 1);
		var sendB = (tsend + (bv * isB.(4))).clip(0, 1);
		var panB = (pan + (bv * isB.(5))).clip(0, 1);

		// CHORD: 1-3 voices, palette slots SPREAD apart
		var nv = pick.(chord, 3) + 1;
		var sp = 1 + (spread * 6).round;
		var voices = if(t == \perc) { [0, 0] ! 3 } { 3.collect { |i|
			var vv = Select.kr((slot + (i * sp)) % 16, pal);
			var on = Latch.kr((i < nv) * (vv >= restT) * (vv <= tieT), trig);
			var mm = root + (decode.(vv) / 100) + octs;
			[Latch.kr(mm, trig * (vv >= restT) * (vv <= tieT)), on]
		} };   // perc plays drums: no pitches
		var vgain = nv.sqrt.reciprocal;
		var sig;

		slots[ti] = slot;
		if(t == \lead) { // screen: frame the lead's palette slot and sequence step
			SendReply.kr(go * (1 - sRest) * (1 - sTie), '/step', slot);
			SendReply.kr(go * useSeq, '/seq', where);
		};
		// bcknobs: MIDI note out (track, 3 notes, voices, length, velocity)
		// (perc sends General MIDI drums: kick 36, hat 42, snare 38)
		SendReply.kr(trg, '/note', [ti] ++ (if(t == \perc) { [Select.kr(slot % 4, [36, 42, 38, 42]), 0, 0] } { voices.collect(_[0]) }) ++ [
			if(t == \perc) { 1 } { nv }, glen.min(stepDur * 2), (accent * 90).clip(1, 127)]);

		sig = switch(t,
			\bass, {
				var env = EnvGen.ar(Env.adsr(0.004, decayB.linexp(0, 1, 0.08, 1.5), hold, rel, 1, -4), gate);
				voices.collect { |vo|
					var f = vo[0].midicps.lag(glide * 0.25);
					var osc = XFade2.ar(Saw.ar(f), Pulse.ar(f, 0.5), -0.4) + (SinOsc.ar(f / 2) * 0.6);
					RLPF.ar(osc, (toneB.linexp(0, 1, 60, 4000) * (1 + (env * 4))).clip(30, 16000), 0.35) * vo[1]
				}.sum * env * 0.5 * vgain
			},
			\lead, {
				// the original voice: two saws, envelope, resonant low-pass
				var env = EnvGen.kr(Env.adsr(0.005, decayB.linexp(0, 1, 0.05, 2.0), hold, rel, 1, -4), gate);
				var cutoff = (filter.linexp(0, 1, 80, 12000).lag(0.05) * (1 + (toneB * 8 * env))).clip(30, 18000);
				voices.collect { |vo|
					var f = vo[0].midicps.lag(glide * 0.3);
					var src = (Saw.ar(f * [1, 1 + detune.linlin(0, 1, 0, 0.02)]).sum + (SinOsc.ar(f / 2) * sub * 1.5)) * env;
					RLPF.ar(src, cutoff, resonance.linlin(0, 1, 1.0, 0.05).lag(0.05)) * vo[1]
				}.sum * vgain
			},
			\bell, {
				var env = EnvGen.ar(Env.adsr(0.002, decayB.linexp(0, 1, 0.2, 4.0), hold, rel, 1, -5), gate);
				var ratio = Select.kr(pick.(fm, 5), [1, 2, 3.5, 1.41, 2.76]);
				voices.collect { |vo|
					var f = vo[0].midicps;
					var modu = SinOsc.ar(f * ratio) * f * toneB.linexp(0, 1, 0.3, 6) * env;
					SinOsc.ar(f + modu) * vo[1]
				}.sum * env * 0.5 * vgain
			},
			\perc, {
				// the slot picks the drum: kick hat snare hat; rests in the palette still silence it
				var drum = Select.kr(slot % 4, [0, 2, 1, 2]);
				var kt = trg * (drum < 1), st = trg * (drum >= 1) * (drum < 2), ht = trg * (drum >= 2);
				var tf = toneB.linexp(0, 1, 0.6, 1.6) * (2 ** ((octave * 4).round - 2) * 0.5).max(0.25);
				var kick = SinOsc.ar(42 * tf + (EnvGen.ar(Env.perc(0.001, 0.07), kt) * 150))
					* EnvGen.ar(Env.perc(0.002, decayB.linexp(0, 1, 0.1, 0.8)), kt);
				var snare = ((BPF.ar(WhiteNoise.ar, 1800 * tf, 0.8) * (0.5 + hold)) + (SinOsc.ar(180 * tf) * (1 - (hold * 0.6))))
					* EnvGen.ar(Env.perc(0.001, decayB.linexp(0, 1, 0.05, 0.4)), st) * 0.6;
				var hat = HPF.ar(WhiteNoise.ar, (7000 * tf).clip(2000, 15000))
					* EnvGen.ar(Env.perc(0.001, rel * 0.25), ht) * 0.3;
				kick + snare + hat
			}
		);
		sig = Pan2.ar(sig * level * Latch.kr(accent, trig), (panB * 2 - 1) * width);
		mix = mix + sig;
		send = send + (sig * sendB);
	};
	LocalOut.kr(slots);

	// the original delay: free time 0.02..1.5 s, ping-pong, freeze holds the loop
	in = LocalIn.ar(2);
	wet = DelayC.ar(send * (1 - freeze) + (in * Select.kr(freeze, [feedback.clip(0, 0.95), 0.999])),
		2, delay.linexp(0, 1, 0.02, 1.5).lag(0.2));
	wet = LeakDC.ar(wet);
	LocalOut.ar(wet.reverse);

	mix = mix + wet;
	verb = FreeVerb2.ar(mix[0], mix[1], 1, 0.85, 0.5) * reverb;
	Out.ar(out, LeakDC.ar((mix + verb) * amp).tanh);
}).writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

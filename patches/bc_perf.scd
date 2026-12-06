// bc_perf: 16-step melody through a resonant filter into a ping-pong delay loop.
// Page 1: filter resonance delay feedback / amp tempo scale.
// Page 2: s1..s16, one knob per step: far left = rest, far right = tie (the note
// keeps sounding), anything between = a note of the chosen scale over two octaves.
// Buttons: 1 play, 2 freeze the delay loop. Sends the playing step as /step for the
// screen's marker. Step decoding and scales come from the @ lines in bc_perf.map.
(
var dir = (thisProcess.nowExecutingPath ?? "patches/bc_perf.scd").dirname;
var cfg = File.readAllString(dir +/+ "bc_perf.map").split($\n)
	.select { |l| l.beginsWith("@") }
	.collect { |l| l.split($ ).reject(_.isEmpty) };
var get = { |key, default| var e = cfg.detect { |d| d[0] == ("@" ++ key) }; if(e.notNil) { e[1].asFloat } { default } };
var root = get.("root", 48), octaves = get.("octaves", 2).asInteger;
var restT = get.("rest", 0.03), tieT = get.("tie", 0.97);
var scales = cfg.select { |d| d[0] == "@scale" }.collect { |d| d.copyToEnd(2).collect(_.asInteger) };
// initial melody: the old 8-note figure (C minor degrees 0 2 4 6 7 6 4 2), each note then a tie
var minorSteps = scales[1].size * octaves;
var initSteps = [0, 2, 4, 6, 7, 6, 4, 2].collect { |d| [restT + ((d + 0.5) / minorSteps * (tieT - restT)), 1.0] }.flat;

SynthDef(\bc_perf, { |out = 0, amp = 0.2, play = 0, freeze = 0,
	filter = 0.5, resonance = 0.2, delay = 0.3, feedback = 0.4, tempo = 0.75, scale = 0.25|
	var steps = 16.collect { |i| ("s" ++ (i + 1)).asSymbol.kr(initSteps[i]) };
	var clock = Impulse.kr(tempo.linexp(0, 1, 1, 16)) * play;    // steps/s; 0.75 = 8
	var step = Stepper.kr(clock, 0, 0, 15);
	var v = Select.kr(step, steps);
	var isRest = v < restT, isTie = v > tieT;
	var isNote = (1 - isRest) * (1 - isTie);
	var norm = (v - restT) / (tieT - restT);
	var sIdx = (scale * scales.size).floor.clip(0, scales.size - 1);
	var midi = Select.kr(sIdx, scales.collect { |sc|
		var len = sc.size, n = len * octaves;
		var d = (norm * n).floor.clip(0, n - 1);
		root + (12 * (d / len).floor) + Select.kr(d % len, sc)
	});
	var freq = Latch.kr(midi, clock * isNote).midicps;           // held through ties and rests
	var open = Latch.kr(1 - isRest, clock) * play;               // rest closes the gate
	var gate = open * (1 - (clock * isNote));                    // a new note dips one block: retrigger
	var env = EnvGen.kr(Env.adsr(0.005, 0.2, 0.5, 0.15), gate);
	var src = Saw.ar(freq * [1, 1.005]).sum * env;
	var cutoff = filter.linexp(0, 1, 80, 12000).lag(0.05);
	var rq = resonance.linlin(0, 1, 1.0, 0.05).lag(0.05);
	var wet, in = LocalIn.ar(2);
	SendReply.kr(clock, '/step', step);
	src = RLPF.ar(src, cutoff, rq);
	// freeze: hold the delay loop (no new input, feedback at about 1)
	wet = DelayC.ar(src * (1 - freeze) + (in * Select.kr(freeze, [feedback.clip(0, 0.95), 0.999])),
		2, delay.linexp(0, 1, 0.02, 1.5).lag(0.2));
	wet = LeakDC.ar(wet);
	LocalOut.ar(wet.reverse);
	Out.ar(out, ((src + wet) * amp).tanh);
}).writeDefFile(thisProcess.argv[0] ?? (File.getcwd +/+ "build/synthdefs"));
0.exit;
)

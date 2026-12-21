//! bcknobs: 16 absolute 14-bit MIDI knobs -> OSC /n_set on one scsynth synth,
//! with an optional 4x4 parameter grid on the Brick's screen (--display). std only.
//!
//! The knob layout comes from the SynthDef itself (control names + defaults), or from
//! `<def>.map` next to it (`@page NAME`, label hints, buttons `b1=play b2=freeze
//! b3=t_mutate:trig b4=fill:hold`). 16 knobs per page. Pickup (soft takeover): after
//! start or a page change a knob only takes over once it crosses the parameter's
//! current value, so nothing jumps.
//!
//! Every patch gets two pages of bcknobs' own after its pages:
//!   MOD  4 modulators (SHAPE, RATE, DEPTH, DEST): slow sources added to any of the
//!        patch's parameters by name.
//!   SYS  clock in (INT / EXT MIDI clock), clock out, notes out, morph time. Kept in
//!        programs/system.txt.
//!
//! Brick buttons: A/B = controller buttons 1/2, L1/R1 = page, X held = FINE (knobs at
//! 1/10), Y = record to <bundle>/recordings/rec-NNN.wav, SELECT = PROGRAMS,
//! SELECT+START = quit.
//!
//! PROGRAMS (SELECT): 16 patch slots, each a patch with 16 sets of its values, in
//! <bundle>/programs/PP/ (see programs.rs). X switches between the two grids:
//!   SETS     the current patch's sets. Moving knob n morphs from the current sound
//!            towards set n (turn it further for more), A loads it, START twice
//!            stores the current sound there, L1/R1 glide to the previous/next stored
//!            set over the SYS morph time.
//!   PATCHES  knob n picks slot n, A loads it (its last used set), START twice puts
//!            the current patch and sound there (as its set 1), L1/R1 load the
//!            previous/next slot.
//!   PARTS    with a Strudel score open, before the other two: the parts of its song and its
//!            scenes, from /tmp/picoterm/parts. A goes there, START twice keeps the mix for
//!            the scene, L1/R1 the part before / after (OSC to picoterm's sclang)
//! B or SELECT goes back. bcknobs starts in the last used patch and set.
//!
//! Pieces: when the PicoCalc terminal (picoterm) is installed, the PATCHES list also
//! shows its pieces (/mnt/SDCARD/picoterm/pieces/*.txt) after the patches, with
//! their text in the panel. A sends /picoterm/open NAME to picoterm's sclang (UDP
//! 57130), which opens the piece on the PicoCalc, and loads the bc_picoterm patch:
//! picoterm's tracks then play through it, and its knob pages (SOUND, MIX, FX) shape
//! them. Without bc_picoterm, the playing patch stays.
//!
//! Strudel scores (*.strudel in the same folder) are listed too; picoterm plays them
//! with rustel. While a score with `slider(value, min, max)`s plays, picoterm lists
//! them in /tmp/picoterm/sliders, and bcknobs shows them on a SCORE page after SYS (L1
//! from the first page), each with the score's own range and steps. A move is sent back
//! as /picoterm/slider SERIAL INDEX VALUE. Scores have a mixer of their own, bc_score: its
//! pages GROUPS and FX shape the four groups the lanes play in. bcknobs changes between
//! it and bc_picoterm when a score or a piece is opened, unless mini tracks play
//! (picoterm then keeps the file /tmp/picoterm/minis). If bc_score isn't installed,
//! bc_picoterm stays, and its pages, which can't change a score, are skipped. A score can
//! set bc_score and the MOD page itself: picoterm writes its settings to /tmp/picoterm/mix.
//!
//! Hot reload (with --spawn): the patch name lives in /tmp/brickcollider/patch. When
//! that file, `<patch>.scsyndef` or `<patch>.map` changes, bcknobs loads the def into
//! scsynth and swaps the running synth in one bundle (new node after the old one, old
//! one freed), carrying over values by name. No audio or UI restart.
//!
//! MIDI: the controller (ALSA card `--controller`, default picope) is read for knobs
//! and buttons. Every other MIDI device gets clock out (from the synth's /clk replies)
//! and notes out (/note: track 1-4 on channels 1-3 and 10, with pitch bend for
//! microtonal pitches, bend range +-2), and may send clock in (EXT: every 6th clock
//! sends t_clk to the synth; start/stop drive play).
//!
//! Usage: bcknobs [--def bc_perf] [--spawn] [--display] [--node 3000] [--port 57110]
//!                [--dev /dev/snd/midiC1D0] [--controller picope] [--synthdefs DIR]
//!                [--programs DIR]
mod browser;
mod compile;
mod fb;
mod font;
mod input;
mod midi;
mod midiio;
mod mods;
mod osc;
mod programs;
mod synthdef;

use osc::Arg;
use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::Read;
use std::net::UdpSocket;
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant};
use synthdef::{Hint, Mode};

/// Physical knob (1..16, rows of 4 from the top left) -> CC number (MSB). On the
/// OpenDeck pico_pe the CC counts down: knob 1 = CC 15 ... knob 16 = CC 0.
const KNOB_CC: [u8; 16] = [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0];

const DEADBAND: u16 = 6; // of 16383
const PICKUP_TOL: f32 = 0.02;
const FINE: f32 = 0.1;
const SEND_INTERVAL: Duration = Duration::from_millis(10); // <=100 msgs/s per knob
const DRAW_INTERVAL: Duration = Duration::from_millis(33); // <=30 fps
const WATCH_INTERVAL: Duration = Duration::from_millis(300);
const PATCH_FILE: &str = "/tmp/brickcollider/patch";
const MODS: usize = 4;
const REC_NODE: i32 = 2900;
const REC_BUF: i32 = 900;
/// The bc_master synth (instrument level), at the tail of the root group.
const MASTER_NODE: i32 = 2800;
/// D-pad held on PATCHES / SETS: first repeat after DPAD_DELAY, then every DPAD_REPEAT.
const DPAD_DELAY: Duration = Duration::from_millis(350);
const DPAD_REPEAT: Duration = Duration::from_millis(80);
/// The PATCHES panel is drawn once the selection has rested this long.
const PANEL_DELAY: Duration = Duration::from_millis(150);
/// SYS LEVEL: the instrument's own volume in dB, LEVEL_LO..LEVEL_HI (0 = off).
const LEVEL_LO: i32 = -30;
const LEVEL_HI: i32 = 12;
const LEVEL_UNITY: f32 = -LEVEL_LO as f32 / (LEVEL_HI - LEVEL_LO) as f32;

fn mtime(p: &Path) -> Option<std::time::SystemTime> { std::fs::metadata(p).ok()?.modified().ok() }

/// What a reload depends on: patch name and the mtimes of its def and map.
fn watch_key(dir: &Path, fallback: &str) -> (String, Option<std::time::SystemTime>, Option<std::time::SystemTime>) {
    let name = std::fs::read_to_string(PATCH_FILE).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| fallback.to_string());
    let (d, m) = (mtime(&dir.join(format!("{name}.scsyndef"))), mtime(&dir.join(format!("{name}.map"))));
    (name, d, m)
}

struct Param {
    name: String,
    value: f32,     // the knob's value (before modulation)
    default: f32,   // the map's / def's default (B + A on a cell resets to it)
    hint: Hint,
    local: bool,    // bcknobs' own (MOD / SYS pages): never sent to the synth
    dirty: bool,
    last_sent: Instant,
    sent: f32,      // last value sent (with modulation)
    score: Option<usize>, // a slider of the score picoterm plays: its index there
}

fn find<'a>(v: &'a [(String, f32)], name: &str) -> Option<f32> { v.iter().find(|(n, _)| n == name).map(|(_, x)| *x) }

/// Patch params from a layout, padded to whole pages, then the MOD and SYS pages.
/// Values come from `carry` by name, else defaults.
fn build_params(layout: Vec<Option<synthdef::KnobMap>>, carry: &[(String, f32)], now: Instant) -> Vec<Option<Param>> {
    let mk = |name: String, default: f32, hint: Hint, local: bool| {
        let value = find(carry, &name).unwrap_or(default);
        Some(Param { name, value, default, hint, local, dirty: false, last_sent: now, sent: value, score: None })
    };
    let mut v: Vec<Option<Param>> = layout.into_iter().map(|k| k.and_then(|k| mk(k.name, k.default, k.hint, false))).collect();
    while v.len() % 16 != 0 { v.push(None); }
    let onoff = || Hint::Enum(vec!["OFF".into(), "ON".into()]);
    for i in 1..=MODS {
        v.push(mk(format!("mod{i}_shape"), 0.0, Hint::Enum(mods::SHAPES.iter().map(|s| s.to_string()).collect()), true));
        v.push(mk(format!("mod{i}_rate"), 0.3, Hint::Exp(0.01, 5.0), true));
        v.push(mk(format!("mod{i}_depth"), 0.5, Hint::Bi, true));
        v.push(mk(format!("mod{i}_dest"), 0.0, Hint::Dest, true));
    }
    v.push(mk("sys_clock".into(), 0.0, Hint::Enum(vec!["INT".into(), "EXT".into()]), true));
    v.push(mk("sys_clkout".into(), 0.0, onoff(), true));
    v.push(mk("sys_notes".into(), 0.0, onoff(), true));
    v.push(mk("sys_morph".into(), 0.4, Hint::Exp(0.5, 120.0), true));
    v.push(mk("sys_level".into(), LEVEL_UNITY, Hint::Int(LEVEL_LO, LEVEL_HI), true)); // dB
    v.extend((0..11).map(|_| None));
    v
}

fn page_titles(patch: &[Option<String>], patch_pages: usize) -> Vec<Option<String>> {
    let mut t: Vec<Option<String>> = patch.to_vec();
    t.resize(patch_pages, None);
    t.push(Some("MOD".into())); t.push(Some("SYS".into()));
    t
}

/// Which marker a synth reply moves: `/step` frames the n-th `:step` knob (palette
/// slot), `/seq` the n-th `:slot` knob (sequence step).
#[derive(Clone, Copy, PartialEq)]
enum Mark { Step, Seq }

enum Ev {
    Bytes(Vec<u8>),       // from the controller
    Realtime(u8),         // clock / start / stop from any MIDI device
    Midi(Option<String>), // controller (dis)connected
    Pad(u16, i32),
    Mark(Mark, usize),
    Clk(bool),            // the synth's 16th-note clock (playing?)
    Note(Vec<f32>),       // track, 3 notes, voices, length, velocity
    Lost,                 // scsynth: our synth node does not exist
    Compiled(String, compile::Outcome), // a patch source finished compiling
}

/// SELECT opens the SETS grid of the playing patch (16 cells; START pressed once arms
/// storing) or, with X, the PATCHES list of every installed patch (`list`, `names`).
struct ProgView { generic: bool, patches: bool, sel: usize, armed: bool, sets: Vec<bool>, list: Option<browser::List>, names: Vec<String>, moved: Instant, panel_drawn: bool }

impl ProgView {
    fn new(s: &State, progs: &Path, _synthdefs: &Path, patches: bool) -> ProgView {
        let sets = programs::sets(progs, &s.def);
        let sel = s.program.unwrap_or(0);
        let (list, names) = if patches {
            let mut names = compile::names(&s.builds.dirs);
            names.extend(piece_names());
            let items = names.iter().map(|d| patch_item(progs, d, &s.def, &s.builds)).collect();
            let i = names.iter().position(|d| *d == s.def).unwrap_or(0);
            (Some(browser::List::new(items, i, 768 - HEADER_H)), names)
        } else { (None, vec![]) };
        ProgView { generic: false, patches, sel, armed: false, sets, list, names, moved: Instant::now() - Duration::from_secs(1), panel_drawn: false }
    }
    /// After loading another patch from the list (`follow`: select it) or a compile:
    /// update the tags (only rows that change are redrawn) and the panel.
    fn retag(&mut self, progs: &Path, def: &str, builds: &Builds, follow: bool) {
        let Some(l) = self.list.as_mut() else { return };
        for (i, d) in self.names.iter().enumerate() { l.set_item(i, patch_item(progs, d, def, builds)); }
        l.panel_dirty = true;
        if follow { if let Some(i) = self.names.iter().position(|d| d == def) { if l.select(i) { self.moved = Instant::now(); } } }
    }
}

/// Compiling patch sources on the device (see compile.rs): the folders, the one being
/// compiled, the patch to load when it is done (and whether to show its sets), and the
/// errors of failed compiles with the source hash they were for.
struct Builds { dirs: compile::Dirs, compiling: Option<String>, then_load: Option<(String, bool)>, failed: HashMap<String, (u64, Vec<String>)> }

impl Builds {
    /// The error lines if `name`'s current source failed to compile.
    fn failure(&self, name: &str) -> Option<&Vec<String>> {
        let (h, lines) = self.failed.get(name)?;
        (compile::hash(&self.dirs, name) == Some(*h)).then_some(lines)
    }
    /// Start compiling `name` on a thread (one at a time); false if busy or no sclang.
    fn start(&mut self, name: &str, tx: &mpsc::Sender<Ev>) -> bool {
        if self.compiling.is_some() || !self.dirs.can_compile() { return false; }
        self.compiling = Some(name.to_string());
        println!("compiling {name}");
        let d = compile::Dirs { sources: self.dirs.sources.clone(), defs: self.dirs.defs.clone(), sclang: self.dirs.sclang.clone() };
        let (name, tx) = (name.to_string(), tx.clone());
        std::thread::spawn(move || { let out = compile::run(&d, &name); let _ = tx.send(Ev::Compiled(name, out)); });
        true
    }
}

/// picoterm's pieces, listed after the patches as "piece:NAME".
const PIECES_DIR: &str = "/mnt/SDCARD/picoterm/pieces";
const PIECE_OPEN: &str = "/tmp/picoterm/piece"; // the piece open on the calc
const MINIS: &str = "/tmp/picoterm/minis"; // exists while one of picoterm's mini tracks plays
const PICOTERM_PORT: u16 = 57130;
const PIECE_PATCH: &str = "bc_picoterm"; // the patch that mixes picoterm's tracks
const SCORE_PATCH: &str = "bc_score"; // the one that mixes the groups of a Strudel score

/// The mixer for a piece or score ("NAME.strudel").
fn mixer_for(piece: &str) -> &'static str { if piece.trim().ends_with(".strudel") { SCORE_PATCH } else { PIECE_PATCH } }

/// The sliders of the playing score, written by picoterm: a serial number, a line
/// "value min max step name" for each, and "end".
const SLIDERS: &str = "/tmp/picoterm/sliders";
const SCORE_SEND_INTERVAL: Duration = Duration::from_millis(30);

fn parse_sliders(text: &str, now: Instant) -> Option<(i32, Vec<Option<Param>>)> {
    let mut lines = text.lines();
    let serial = lines.next()?.trim().parse().ok()?;
    let mut v = vec![];
    loop {
        let l = lines.next()?; // no "end" yet: half written
        if l == "end" { break; }
        let mut f = l.splitn(5, ' ');
        let mut num = || f.next()?.parse::<f64>().ok();
        let (x, lo, hi, step) = (num()?, num()?, num()?, num()?);
        let name = f.next()?.to_string();
        let value = if hi > lo { (((x - lo) / (hi - lo)) as f32).clamp(0.0, 1.0) } else { 0.0 };
        let i = v.len();
        v.push(Some(Param { name, value, default: value, hint: Hint::Real(lo, hi, step), local: true, dirty: false, last_sent: now, sent: value, score: Some(i) }));
    }
    if v.is_empty() { return None; }
    while v.len() % 16 != 0 { v.push(None); }
    Some((serial, v))
}

/// The mixer settings a score asks for with its `// mix` and `// move` lines, written by
/// picoterm: a serial number (a new one each time a score starts), a line "name value" for
/// each setting and "end". Values are as the screen shows them: -0.3, D8TH, SYNTH_FILT.
const MIX: &str = "/tmp/picoterm/mix";

fn parse_mix(text: &str) -> Option<(String, Vec<(String, String)>)> {
    let mut lines = text.lines();
    let serial = lines.next()?.trim().to_string();
    let mut v = vec![];
    loop {
        let l = lines.next()?; // no "end" yet: half written
        if l == "end" { return Some((serial, v)); }
        let (n, x) = l.split_once(' ')?;
        v.push((n.to_string(), x.trim().to_string()));
    }
}

/// The parts of the open score's song and its scenes, written by picoterm: a line
/// "CURRENT PERCENT SCENE" (the part that plays, from 1, 0 = none; how far it is; the scene
/// that plays or "-"), a line "part A 16" for each part (scene, bars), a line "scene A 5" for
/// each scene (lanes), and "end".
const PARTS: &str = "/tmp/picoterm/parts";
const PART_CELLS: usize = 12; // the last row has the scenes

#[derive(Default, PartialEq, Clone, Debug)]
struct Parts { cur: usize, percent: u32, scene: String, parts: Vec<(String, u32)>, scenes: Vec<(String, u32)> }

impl Parts {
    fn parse(text: &str) -> Option<Parts> {
        let mut lines = text.lines();
        let mut f = lines.next()?.split(' ');
        let mut p = Parts { cur: f.next()?.parse().ok()?, percent: f.next()?.parse().ok()?, scene: f.next()?.to_string(), ..Default::default() };
        loop {
            let l = lines.next()?; // no "end" yet: half written
            if l == "end" { return Some(p); }
            let mut f = l.split(' ');
            let (kind, name, n) = (f.next()?, f.next()?.to_string(), f.next()?.parse().ok()?);
            match kind { "part" => p.parts.push((name, n)), "scene" => p.scenes.push((name, n)), _ => {} }
        }
    }
    /// The first part on the screen: songs of more than 12 parts turn the page.
    fn first(&self) -> usize { self.cur.saturating_sub(1) / PART_CELLS * PART_CELLS }
    /// Cell k: (part's number from 1, scene, bars or lanes); number 0: one of the scenes.
    fn cell(&self, k: usize) -> Option<(usize, &str, u32)> {
        if k >= PART_CELLS {
            let name = ["A", "B", "C", "D"].get(k - PART_CELLS)?;
            return self.scenes.iter().find(|x| x.0 == *name).map(|x| (0, x.0.as_str(), x.1));
        }
        let i = self.first() + k;
        self.parts.get(i).map(|x| (i + 1, x.0.as_str(), x.1))
    }
    fn playing(&self, k: usize) -> bool {
        match self.cell(k) { Some((0, name, _)) => self.scene == name, Some((n, ..)) => n == self.cur, None => false }
    }
}

/// A message to picoterm's sclang.
fn tell_picoterm(addr: &str, args: &[Arg]) {
    let m = osc::msg(addr, args);
    if let Err(e) = std::net::UdpSocket::bind("127.0.0.1:0").and_then(|u| u.send_to(&m, ("127.0.0.1", PICOTERM_PORT))) { eprintln!("{addr}: {e}"); }
}

/// What the score set last. A parameter moved by hand since then is left alone until
/// the score starts again.
#[derive(Default)]
struct ScoreMix { serial: String, set: HashMap<String, f32>, yours: Vec<String> }

impl ScoreMix {
    /// The mixer as it is now becomes the sound of a scene: "name value default?" for each
    /// setting. From here on the score moves the knobs again that were moved by hand.
    fn store(&mut self, s: &State) -> String {
        let mut out = String::new();
        for p in s.params.iter().flatten().filter(|p| p.score.is_none() && !p.name.starts_with("sys_")) {
            let text = s.label(p);
            out += &format!("{} {} {}\n", p.name, text.trim_start_matches('+'), u8::from((p.value - p.default).abs() < 1e-3));
            if self.set.contains_key(&p.name) || self.yours.contains(&p.name) { self.set.insert(p.name.clone(), p.value); }
        }
        self.yours.clear();
        out
    }
    /// Only what changed since the last time is set, so that the rest can be played by
    /// hand. A start sets everything: what the score doesn't name goes to its default. A
    /// score without any settings takes back those of the one before.
    fn apply(&mut self, s: &mut State, serial: String, list: &[(String, String)]) {
        let start = serial != self.serial;
        if start { self.yours.clear(); }
        let mut want: HashMap<String, f32> = HashMap::new();
        for (n, text) in list {
            match s.params.iter().flatten().find(|p| p.name == *n && p.score.is_none() && !n.starts_with("sys_")).and_then(|p| s.read_value(&p.hint, text)) {
                Some(v) => { want.insert(n.clone(), v); }
                None => if start { println!("score mix: {n} {text}?") },
            }
        }
        let all = start && !list.is_empty();
        for slot in 0..s.params.len() {
            let Some(p) = s.params[slot].as_mut().filter(|p| p.score.is_none() && !p.name.starts_with("sys_")) else { continue };
            let (new, was) = (want.get(&p.name).copied(), self.set.get(&p.name).copied());
            if !start && was.is_some_and(|w| (w - p.value).abs() > 1e-4) && !self.yours.contains(&p.name) { self.yours.push(p.name.clone()); }
            let Some(v) = new.or(if was.is_some() || all { Some(p.default) } else { None }) else { continue };
            if self.yours.contains(&p.name) || (!start && new == was) || v == p.value { continue; }
            p.value = v; p.dirty = true;
            if slot / 16 == s.page { s.knobs[slot % 16].picked = false; } // the knob picks it up again
        }
        self.serial = serial;
        self.set = want;
    }
}

fn piece_names() -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(PIECES_DIR).map(|d| d.flatten()
        .filter_map(|e| e.file_name().to_str().and_then(|n| n.strip_suffix(".txt").or(Some(n).filter(|n| n.ends_with(".strudel")))).map(|n| format!("piece:{n}")))
        .collect()).unwrap_or_default();
    v.sort();
    v
}

fn piece_item(name: &str) -> browser::Item {
    let open = std::fs::read_to_string(PIECE_OPEN).is_ok_and(|p| p.trim() == name);
    let score = name.strip_suffix(".strudel");
    browser::Item { label: score.unwrap_or(name).to_uppercase(), note: if score.is_some() { "SCORE" } else { "PIECE" }.into(), tag: open.then(|| ("ON CALC".to_string(), GREEN)) }
}

/// Ask picoterm to open a piece on the PicoCalc.
fn open_piece(name: &str) {
    let m = osc::msg("/picoterm/open", &[Arg::S(name)]);
    match std::net::UdpSocket::bind("127.0.0.1:0").and_then(|u| u.send_to(&m, ("127.0.0.1", PICOTERM_PORT))) {
        Ok(_) => println!("piece {name} -> picoterm"),
        Err(e) => eprintln!("piece {name}: {e}"),
    }
}

/// "bc_perf" -> "PERF".
fn pretty(def: &str) -> String { def.strip_prefix("bc_").unwrap_or(def).to_uppercase() }

fn patch_item(progs: &Path, def: &str, playing: &str, b: &Builds) -> browser::Item {
    if let Some(p) = def.strip_prefix("piece:") { return piece_item(p); }
    let n = programs::sets(progs, def).iter().filter(|&&x| x).count();
    let note = match n { 0 => String::new(), 1 => "1 SET".into(), n => format!("{n} SETS") };
    let tag = if b.compiling.as_deref() == Some(def) { Some(("COMPILING", CYAN)) }
        else if b.failure(def).is_some() { Some(("ERROR", RED)) }
        else if def == playing { Some(("PLAYING", GREEN)) }
        else { match compile::status(&b.dirs, def) { compile::Status::New => Some(("NEW", YELLOW)), compile::Status::Changed => Some(("CHANGED", YELLOW)), _ => None } };
    browser::Item { label: pretty(def), note, tag: tag.map(|(t, c)| (t.to_string(), c)) }
}

/// A morph from the sound as it was (`from`) towards a stored program: by a knob on the
/// PROGRAMS page (`start` = where that knob was), or a timed glide.
struct Morph { target: usize, from: Vec<(String, f32)>, to: programs::Program, amount: f32, start: Option<f32>, glide: Option<(Instant, f32)> }

#[derive(Clone, Copy, Default)]
struct Knob { raw: Option<u16>, picked: bool }

struct Btn { map: synthdef::ButtonMap, on: bool }

struct State {
    def: String,
    params: Vec<Option<Param>>, // page-major, 16 per page
    offs: Vec<f32>,             // modulation per param
    knobs: [Knob; 16],
    buttons: Vec<Btn>,
    page: usize,
    pages: usize,
    midi: Option<String>,
    music: synthdef::Music,
    titles: Vec<Option<String>>,
    step: Option<usize>, // palette slot from the synth's /step replies
    seq: Option<usize>,  // sequence step from /seq replies
    view: Option<ProgView>,
    program: Option<usize>, // the set of the playing patch last loaded or stored
    morph: Option<Morph>,
    fine: bool,
    rec: Option<(Instant, String)>,
    vol_shown: Option<Instant>, // volume buttons pressed: show VOL in the header for a while
    hw_vol: Option<i32>, // the codec's "digital volume" (0..63, 0 = loudest), if read
    builds: Builds,
    score: i32, // serial number of the score sliders shown
    parts: Option<Parts>,    // the open score's song and scenes
    part_next: Option<usize>, // the cell of PARTS that was asked for and doesn't play yet
    only_score: bool, // a score is open on the calc: the mixer's pages can't change it, skip them
    focus: Option<usize>, // the cell the d-pad cursor is on (shown once the d-pad is used)
}

/// Buttons for a (re)loaded layout. Toggles keep their state by name; "play"
/// starts on when bcknobs spawns the synth; others start at the def's default.
fn build_buttons(maps: Vec<synthdef::ButtonMap>, old: &[Btn], spawn: bool) -> Vec<Btn> {
    maps.into_iter().map(|m| {
        let on = match m.mode {
            Mode::Toggle => old.iter().find(|b| b.map.name == m.name).map_or(m.default > 0.5 || (spawn && m.name == "play"), |b| b.on),
            _ => false,
        };
        Btn { map: m, on }
    }).collect()
}

fn fmt_sig(x: f32) -> String { if x < 1.0 { format!("{x:.3}") } else if x < 10.0 { format!("{x:.2}") } else { format!("{x:.0}") } }

impl State {
    /// SELECT shows the parts of the score that is open, not the mixer's own sets.
    fn parts_shown(&self) -> bool { self.def == SCORE_PATCH && self.parts.is_some() && self.view.as_ref().is_some_and(|v| !v.patches && !v.generic) }
    /// Grid slot of the i-th knob with this hint (`:step` = palette, `:slot` = sequence).
    fn nth_slot(&self, hint: &Hint, i: usize) -> Option<usize> {
        self.params.iter().enumerate().filter(|(_, p)| p.as_ref().is_some_and(|p| p.hint == *hint)).nth(i).map(|(slot, _)| slot)
    }
    fn mark_slot(&self, m: Mark, i: usize) -> Option<usize> {
        self.nth_slot(&if m == Mark::Step { Hint::Step } else { Hint::Slot }, i)
    }
    fn get(&self, name: &str) -> f32 { self.params.iter().flatten().find(|p| p.name == name).map_or(0.0, |p| p.value) }
    fn choice(&self, name: &str, n: usize) -> usize { Hint::choice(self.get(name), n) }
    fn patch_slots(&self) -> Vec<usize> { self.params.iter().enumerate().filter(|(_, p)| p.as_ref().is_some_and(|p| !p.local)).map(|(i, _)| i).collect() }
    /// A MOD page DEST value -> the param slot it names (None = OFF).
    fn dest(&self, v: f32) -> Option<usize> {
        let slots = self.patch_slots();
        let i = Hint::choice(v, slots.len() + 1);
        if i == 0 { None } else { slots.get(i - 1).copied() }
    }
    fn step_label(&self, v: f32) -> String {
        let scale = self.params.iter().flatten().find(|p| p.hint == Hint::Scale).map_or(0.0, |p| p.value);
        self.music.step_label(v, scale)
    }
    fn label(&self, p: &Param) -> String { self.label_v(&p.hint, p.value) }
    fn label_v(&self, hint: &Hint, v: f32) -> String {
        match hint {
            Hint::Value => format!("{:.3}", v),
            Hint::Scale => self.music.scale_name(v).to_string(),
            Hint::Step => self.step_label(v),
            Hint::Slot => {
                let palette = self.params.iter().flatten().filter(|q| q.hint == Hint::Step).count().max(1);
                match self.music.slot_index(v, palette) {
                    None if v < self.music.rest => "REST".into(),
                    None => "TIE".into(),
                    Some(i) => {
                        let note = self.nth_slot(&Hint::Step, i).and_then(|k| self.params[k].as_ref()).map(|q| self.step_label(q.value));
                        match note { Some(n) => format!("{}:{n}", i + 1), None => format!("{}", i + 1) }
                    }
                }
            }
            Hint::Enum(names) => names.get(Hint::choice(v, names.len())).cloned().unwrap_or_default(),
            Hint::Int(lo, hi) => format!("{}", lo + (v.clamp(0.0, 1.0) * (hi - lo) as f32).round() as i32),
            Hint::Exp(lo, hi) => fmt_sig(Hint::exp(v, *lo, *hi)),
            Hint::Bi => format!("{:+.2}", v * 2.0 - 1.0),
            Hint::Real(lo, hi, step) => Hint::real_text(v, *lo, *hi, *step),
            Hint::Dest => self.dest(v).and_then(|i| self.params[i].as_ref()).map_or("OFF".into(), |q| q.name.to_uppercase()),
        }
    }
    /// The other way round: the knob position for a value as the screen shows it.
    fn read_value(&self, hint: &Hint, text: &str) -> Option<f32> {
        let middle = |i: usize, n: usize| (i as f32 + 0.5) / n as f32;
        let num = || text.parse::<f32>().ok().filter(|x| x.is_finite());
        let v = match hint {
            Hint::Enum(names) => middle(names.iter().position(|n| n.eq_ignore_ascii_case(text))?, names.len()),
            Hint::Dest => {
                let slots = self.patch_slots();
                let i = if text.eq_ignore_ascii_case("off") { 0 } else { 1 + slots.iter().position(|&k| self.params[k].as_ref().is_some_and(|p| p.name.eq_ignore_ascii_case(text)))? };
                middle(i, slots.len() + 1)
            }
            Hint::Bi => (num()? + 1.0) / 2.0,
            Hint::Exp(lo, hi) => (num()?.max(*lo) / lo).ln() / (hi / lo).ln(),
            Hint::Int(lo, hi) => (num()? - *lo as f32) / (hi - lo) as f32,
            Hint::Value => num()?,
            _ => return None, // notes and tunings
        };
        Some(v.clamp(0.0, 1.0))
    }
    /// Without the controller (A held + an arrow): the value one step from slot's.
    /// Lists, whole numbers, tunings, notes and MOD destinations move to the middle of
    /// the next choice; other values by 2% (`fine`, X held: 0.2%).
    fn pad_value(&self, slot: usize, dir: f32, fine: bool) -> Option<f32> {
        let p = self.params.get(slot)?.as_ref()?;
        if let Hint::Real(lo, hi, step) = p.hint { // at least one of the slider's own steps
            let d = step.max((hi - lo) * if fine { 0.002 } else { 0.02 });
            let v = ((Hint::real(p.value, lo, hi, step) + dir as f64 * d - lo) / (hi - lo)) as f32;
            return Some(((Hint::real(v, lo, hi, step) - lo) / (hi - lo)) as f32);
        }
        let discrete = matches!(p.hint, Hint::Enum(_) | Hint::Int(..) | Hint::Dest | Hint::Scale | Hint::Step | Hint::Slot);
        if !discrete { return Some((p.value + dir * if fine { 0.002 } else { 0.02 }).clamp(0.0, 1.0)); }
        let at = |v: f32| self.label_v(&p.hint, v);
        let (here, d) = (at(p.value), dir * 0.001);
        let mut v = p.value;
        while (0.0..=1.0).contains(&(v + d)) && at(v + d) == here { v += d; } // to the edge of this choice
        if !(0.0..=1.0).contains(&(v + d)) { return Some(p.value); }          // already the last one
        let start = v + d;
        let next = at(start);
        let mut end = start;
        while (0.0..=1.0).contains(&(end + d)) && at(end + d) == next { end += d; }
        Some(((start + end) / 2.0).clamp(0.0, 1.0))
    }
    /// The current sound as a program: knob values (MOD page included, SYS not) and
    /// toggle buttons except play.
    fn snapshot(&self) -> programs::Program {
        let mut values: Vec<(String, f32)> = self.params.iter().flatten().filter(|p| !p.name.starts_with("sys_") && p.score.is_none()).map(|p| (p.name.clone(), p.value)).collect();
        for b in self.buttons.iter().filter(|b| b.map.mode == Mode::Toggle && b.map.name != "play") {
            values.push((b.map.name.clone(), b.on as i32 as f32));
        }
        programs::Program { def: self.def.clone(), values }
    }
    /// Every value by name, buttons included: what a reload or morph starts from.
    fn carry(&self) -> Vec<(String, f32)> {
        let mut v: Vec<(String, f32)> = self.params.iter().flatten().filter(|p| p.score.is_none()).map(|p| (p.name.clone(), p.value)).collect();
        for b in self.buttons.iter().filter(|b| b.map.mode == Mode::Toggle) { v.push((b.map.name.clone(), b.on as i32 as f32)); }
        v
    }
    /// The first score page (= the number of pages if there are none).
    fn score_page(&self) -> usize { self.params.iter().position(|p| p.as_ref().is_some_and(|p| p.score.is_some())).unwrap_or(self.params.len()) / 16 }
    /// Take the score pages off the end, or put them back.
    fn take_score(&mut self) -> Vec<Option<Param>> {
        let n = self.score_page();
        self.titles.truncate(n);
        self.params.split_off((n * 16).min(self.params.len()))
    }
    fn put_score(&mut self, v: Vec<Option<Param>>) {
        self.titles.resize(self.params.len().div_ceil(16), None);
        self.titles.extend(v.chunks(16).map(|_| Some("SCORE".to_string())));
        self.params.extend(v);
        self.offs = vec![0.0; self.params.len()];
        self.pages = self.params.len().div_ceil(16).max(1);
    }
    /// Another score plays (or none): show its sliders. The first time they appear their
    /// page comes up, and it goes back to the first page when they are gone.
    fn set_score(&mut self, new: Option<(i32, Vec<Option<Param>>)>) {
        let old = self.take_score();
        let first = self.score_page();
        let on_score = self.page >= first;
        let (serial, v) = new.unwrap_or_default();
        self.score = serial;
        let same = |k: usize, at: usize| match (old.get(at + k), v.get(at + k)) {
            (Some(Some(a)), Some(Some(b))) => a.name == b.name && a.hint == b.hint && self.label(a) == self.label(b), _ => false };
        // a knob keeps its slider if the new score has it there with the same value
        if on_score { let at = (self.page - first) * 16; let keep: Vec<bool> = (0..16).map(|k| same(k, at)).collect();
            for (kn, keep) in self.knobs.iter_mut().zip(keep) { if !keep { kn.picked = false; } } }
        let appeared = old.is_empty() && !v.is_empty();
        self.put_score(v);
        if appeared { self.page = first; self.unpick(); }
        else if self.page >= self.pages { self.page = if on_score && self.pages > first { first } else { 0 }; self.unpick(); }
    }
    /// The pages to walk through: all, or with `only_score` SYS (the last page of the
    /// patch) and the score's own.
    fn shown_pages(&self) -> Vec<usize> {
        let from = if self.only_score { self.score_page().saturating_sub(1) } else { 0 };
        (from..self.pages).collect()
    }
    fn turn_page(&mut self, up: bool) {
        let v = self.shown_pages();
        let i = v.iter().position(|&p| p == self.page).unwrap_or(0);
        self.page = v[if up { (i + 1) % v.len() } else { (i + v.len() - 1) % v.len() }];
        self.unpick(); // keep raw: crossing still detectable
    }
    /// Never stay on a page that isn't shown: go to the score's first, or SYS without one.
    fn leave_hidden(&mut self) -> bool {
        if self.shown_pages().contains(&self.page) { return false; }
        self.page = self.score_page().min(self.pages - 1);
        self.unpick();
        true
    }
    fn slot(&self, k: usize) -> usize { self.page * 16 + k }
    fn param(&self, k: usize) -> Option<&Param> { self.params.get(self.slot(k)).and_then(|p| p.as_ref()) }
    fn unpick(&mut self) { for kn in self.knobs.iter_mut() { kn.picked = false; } }
    fn play_on(&self) -> bool { self.buttons.iter().any(|b| b.map.name == "play" && b.on) }
}

fn button_names(s: &State) -> String {
    s.buttons.iter().map(|b| format!("b{}={}:{:?}", b.map.n, b.map.name, b.map.mode).to_lowercase()).collect::<Vec<_>>().join(" ")
}

/// /s_new args setting every patch control and toggle/hold button to its current value,
/// plus `ext` (SYS clock in) for patches that follow an external clock.
fn synth_args<'a>(s: &'a State, def: &'a str, node: i32, action: i32, target: i32) -> Vec<Arg<'a>> {
    let mut a = vec![Arg::S(def), Arg::I(node), Arg::I(action), Arg::I(target)];
    for p in s.params.iter().flatten().filter(|p| !p.local) { a.push(Arg::S(&p.name)); a.push(Arg::F(p.sent)); }
    for b in s.buttons.iter().filter(|b| b.map.mode != Mode::Trig) { a.push(Arg::S(&b.map.name)); a.push(Arg::F(b.on as i32 as f32)); }
    a.push(Arg::S("ext")); a.push(Arg::F(s.choice("sys_clock", 2) as f32));
    a
}

// ---- MIDI input --------------------------------------------------------------

/// Reader thread for one device: the controller's bytes go to the knob parser; realtime
/// bytes (clock, start, stop) from any device are forwarded. Ends when unplugged.
fn midi_reader(dev: String, ctrl: bool, active: Arc<Mutex<HashSet<String>>>, tx: mpsc::Sender<Ev>) {
    if let Ok(mut f) = File::open(&dev) {
        if ctrl && tx.send(Ev::Midi(Some(dev.clone()))).is_err() { return; }
        if !ctrl { println!("MIDI in {dev}"); }
        let mut buf = [0u8; 256];
        loop {
            let n = match f.read(&mut buf) { Ok(0) | Err(_) => break, Ok(n) => n };
            for &b in &buf[..n] { if b >= 0xF8 && tx.send(Ev::Realtime(b)).is_err() { return; } }
            if ctrl && tx.send(Ev::Bytes(buf[..n].to_vec())).is_err() { return; }
        }
        if ctrl && tx.send(Ev::Midi(None)).is_err() { return; }
    }
    active.lock().unwrap().remove(&dev);
}

/// Every second: start readers for new MIDI devices and open outputs for new non-controller ones.
fn midi_scanner(fixed: Option<String>, want: String, outs: Arc<Mutex<midiio::Outs>>, tx: mpsc::Sender<Ev>) {
    let active: Arc<Mutex<HashSet<String>>> = Arc::default();
    loop {
        let devs = midiio::devices();
        let ctrl = midiio::controller(&devs, fixed.as_deref(), &want);
        let mut paths: Vec<String> = devs.iter().map(|(p, _)| p.clone()).collect();
        if let Some(f) = &fixed { if !paths.contains(f) { paths.push(f.clone()); } }
        for p in paths {
            if active.lock().unwrap().insert(p.clone()) {
                let (tx, active, is_ctrl) = (tx.clone(), active.clone(), Some(&p) == ctrl.as_ref());
                std::thread::spawn(move || midi_reader(p, is_ctrl, active, tx));
            }
        }
        outs.lock().unwrap().refresh(&devs, ctrl.as_deref());
        std::thread::sleep(Duration::from_secs(1));
    }
}

/// MIDI clock out: on each synth 16th, 6 clocks spread over the measured 16th.
fn clock_thread(rx: mpsc::Receiver<Duration>, outs: Arc<Mutex<midiio::Outs>>) {
    for iv in rx {
        outs.lock().unwrap().send(&[midiio::CLOCK]);
        let gap = iv.mul_f32(0.98 / 6.0);
        for _ in 0..5 { std::thread::sleep(gap); outs.lock().unwrap().send(&[midiio::CLOCK]); }
    }
}

// ---- drawing -------------------------------------------------------------
const BG: u32 = 0xFF0E1013;
const CELL: u32 = 0xFF1C2025;
const CELL_EMPTY: u32 = 0xFF15181B;
const DIM: u32 = 0xFF4A525A;
const NAME: u32 = 0xFFA8B2BC;
const VALUE: u32 = 0xFFFFFFFF;
const BAR_BG: u32 = 0xFF2E353C;
const BAR: u32 = 0xFFFF9020;
const BAR_WAIT: u32 = 0xFF7A4A1E;
const GREEN: u32 = 0xFF3CD070;
const CYAN: u32 = 0xFF40C8F0;
const RED: u32 = 0xFFF05050;
const YELLOW: u32 = 0xFFF0D040;
const HEADER_H: usize = 48;
const PLAYING: u32 = 0xFF3CD070;

/// Right side of the header: REC time, FINE, EXT clock; then MIDI state.
fn draw_status(fb: &mut fb::Fb, s: &State, now: Instant) {
    match &s.midi { Some(_) => fb.text(1024 - 16 - 4 * 18, 14, 3, GREEN, "MIDI"), None => fb.text(1024 - 16 - 7 * 18, 14, 3, RED, "NO MIDI") };
    let x = if s.midi.is_some() { 1024 - 16 - 4 * 18 - 8 } else { 1024 - 16 - 7 * 18 - 8 };
    let (txt, col) = if let Some(t) = s.vol_shown.filter(|t| now.duration_since(*t) < Duration::from_secs(2)) {
        let _ = t;
        (s.hw_vol.map_or("VOL --".into(), |r| format!("VOL {}", hw_percent(r))), GREEN)
    } else if let Some(n) = &s.builds.compiling {
        (format!("COMPILING {}", pretty(n)), CYAN)
    } else if let Some((t, _)) = &s.rec {
        let e = now.duration_since(*t).as_secs();
        (format!("REC {}:{:02}", e / 60, e % 60), RED)
    } else if s.fine { ("FINE".to_string(), YELLOW) } else if s.choice("sys_clock", 2) == 1 { ("EXT".to_string(), CYAN) } else { (String::new(), DIM) };
    let w = txt.chars().count() * 12;
    if w > 0 { fb.text(x - w, 18, 2, col, &txt); }
}

fn draw_header(fb: &mut fb::Fb, s: &State, now: Instant) {
    fb.rect(0, 0, fb.w, HEADER_H, BG);
    if let Some(v) = &s.view {
        let parts = s.parts_shown();
        let w = fb.text(16, 14, 3, GREEN, if v.patches { "PATCHES" } else if parts { "PARTS" } else { "SETS" });
        let (txt, col) = if v.armed && parts { ("START AGAIN: KEEP THIS MIX FOR THE SCENE   B: CANCEL".to_string(), RED) }
            else if parts { ("A GO   START KEEP MIX   X PATCHES / SETS".to_string(), NAME) }
            else if v.armed { (format!("START AGAIN: STORE TO SET {:02}   B: CANCEL", v.sel + 1), RED) }
            else if let Some(m) = &s.morph { (format!("{} TO SET {:02}  {:.0}%", if m.glide.is_some() { "GLIDE" } else { "MORPH" }, m.target + 1, m.amount * 100.0), CYAN) }
            else if let Some(l) = &v.list { (format!("{} OF {}", l.sel + 1, l.len()), DIM) }
            else { (format!("{}  KNOB MORPH  A LOAD  START STORE  X PATCHES", pretty(&s.def)), NAME) };
        fb.text(16 + w + 24, 18, 2, col, &txt);
        draw_status(fb, s, now);
        return;
    }
    // page name from the map's @page, else the patch name
    let title = s.titles.get(s.page).cloned().flatten().unwrap_or_else(|| s.def.clone()).to_uppercase();
    let name: String = title.chars().take(8).collect();
    let w = fb.text(16, 14, 3, NAME, &name);
    let shown = s.shown_pages();
    if shown.len() > 1 { fb.text(16 + w + 6, 18, 2, DIM, &format!("{}/{}", shown.iter().position(|&p| p == s.page).unwrap_or(0) + 1, shown.len())); }
    for b in &s.buttons {
        let label: String = b.map.name.trim_start_matches("t_").chars().take(6).collect();
        let col = if !b.on { DIM } else if b.map.name == "play" { GREEN } else { CYAN };
        fb.text(232 + (b.map.n - 1) * 130, 18, 2, col, &format!("{} {label}", b.map.n));
    }
    draw_status(fb, s, now);
}

fn draw_cell(fb: &mut fb::Fb, s: &State, k: usize) {
    let (cw, ch) = (fb.w / 4, (fb.h - HEADER_H) / 4);
    let (x, y) = ((k % 4) * cw, HEADER_H + (k / 4) * ch);
    fb.rect(x, y, cw, ch, BG);
    let (ix, iy, iw, ih) = (x + 4, y + 4, cw - 8, ch - 8);
    let Some(p) = s.param(k) else {
        if s.focus == Some(k) { fb.rect(ix - 4, iy - 4, iw + 8, ih + 8, CYAN); }
        fb.rect(ix, iy, iw, ih, CELL_EMPTY);
        fb.text(ix + 12, iy + 12, 3, DIM, &format!("{}", k + 1));
        return;
    };
    let kn = s.knobs[k];
    let slot = s.slot(k);
    let playing = s.step.and_then(|i| s.mark_slot(Mark::Step, i)) == Some(slot) || s.seq.and_then(|i| s.mark_slot(Mark::Seq, i)) == Some(slot);
    if playing { fb.rect(ix - 4, iy - 4, iw + 8, ih + 8, PLAYING); } // playing slot / step: green frame
    if s.focus == Some(k) { fb.rect(ix - 4, iy - 4, iw + 8, ih + 8, CYAN); } // the d-pad cursor
    fb.rect(ix, iy, iw, ih, CELL);
    let name: String = p.name.chars().take((iw - 24) / 18).collect();
    fb.text(ix + 12, iy + 12, 3, if p.local { CYAN } else { NAME }, &name);
    let label = s.label(p);
    let scale = match label.chars().count() { 0..=6 => 6, 7 => 5, 8..=9 => 4, _ => 3 };
    let label: String = label.chars().take((iw - 24) / (6 * scale)).collect();
    fb.text(ix + 12, iy + 52, scale, VALUE, &label);
    let (bx, by, bw, bh) = (ix + 12, iy + ih - 40, iw - 24, 24);
    fb.rect(bx, by, bw, bh, BAR_BG);
    fb.rect(bx, by, (p.value.clamp(0.0, 1.0) * bw as f32) as usize, bh, if kn.picked || s.fine { BAR } else { BAR_WAIT });
    let off = s.offs.get(slot).copied().unwrap_or(0.0);
    if off != 0.0 { // where modulation has it now
        let mx = bx + (((p.value + off).clamp(0.0, 1.0)) * (bw - 4) as f32) as usize;
        fb.rect(mx, by + 4, 4, bh - 8, CYAN);
    }
    if let (false, false, Some(raw)) = (kn.picked, s.fine, kn.raw) {
        // where the knob physically is, until it picks the value up
        let mx = bx + ((raw as f32 / 16383.0) * (bw - 4) as f32) as usize;
        fb.rect(mx, by - 6, 4, bh + 12, VALUE);
    }
}

/// A cell of PARTS: a part of the song, or in the last row a scene.
fn draw_part_cell(fb: &mut fb::Fb, s: &State, v: &ProgView, p: &Parts, k: usize) {
    let (cw, ch) = (fb.w / 4, (fb.h - HEADER_H) / 4);
    let (x, y) = ((k % 4) * cw, HEADER_H + (k / 4) * ch);
    fb.rect(x, y, cw, ch, BG);
    let (ix, iy, iw, ih) = (x + 4, y + 4, cw - 8, ch - 8);
    let playing = p.playing(k);
    let frame = if v.sel == k { Some(if v.armed { RED } else { CYAN }) } else if playing { Some(GREEN) } else { None };
    if let Some(c) = frame { fb.rect(ix - 4, iy - 4, iw + 8, ih + 8, c); }
    let Some((n, scene, size)) = p.cell(k) else {
        fb.rect(ix, iy, iw, ih, CELL_EMPTY);
        if k >= PART_CELLS { fb.text(ix + 12, iy + 12, 3, DIM, &format!("SCENE {}", ["A", "B", "C", "D"][k - PART_CELLS])); }
        return;
    };
    fb.rect(ix, iy, iw, ih, CELL);
    let title = if n == 0 { "SCENE".to_string() } else { format!("{n}") };
    fb.text(ix + 12, iy + 12, 3, if playing { GREEN } else { NAME }, &title);
    fb.text(ix + 12, iy + 52, 6, VALUE, scene);
    let waits = s.part_next == Some(k);
    let text = if waits { "NEXT".to_string() } else if n == 0 { format!("{size} LANES") }
        else if playing { format!("{} LEFT", size - (size * p.percent.min(99)) / 100) } else { format!("{size} BARS") };
    fb.text(ix + 60, iy + 66, 3, if waits { CYAN } else if playing { GREEN } else { DIM }, &text);
    if n > 0 {
        fb.rect(ix + 12, iy + ih - 30, iw - 24, 14, BAR_BG);
        if playing { fb.rect(ix + 12, iy + ih - 30, (iw - 24) * p.percent.min(100) as usize / 100, 14, GREEN); }
    }
}

fn draw_prog_cell(fb: &mut fb::Fb, s: &State, v: &ProgView, k: usize) {
    if let (true, Some(p)) = (s.parts_shown(), &s.parts) { return draw_part_cell(fb, s, v, p, k); }
    let (cw, ch) = (fb.w / 4, (fb.h - HEADER_H) / 4);
    let (x, y) = ((k % 4) * cw, HEADER_H + (k / 4) * ch);
    fb.rect(x, y, cw, ch, BG);
    let (ix, iy, iw, ih) = (x + 4, y + 4, cw - 8, ch - 8);
    let loaded = s.program == Some(k);
    let frame = if v.sel == k { Some(if v.armed { RED } else { CYAN }) } else if loaded { Some(GREEN) } else { None };
    if let Some(c) = frame { fb.rect(ix - 4, iy - 4, iw + 8, ih + 8, c); }
    let full = v.sets.get(k).copied().unwrap_or(false);
    fb.rect(ix, iy, iw, ih, if full { CELL } else { CELL_EMPTY });
    fb.text(ix + 12, iy + 12, 3, NAME, &format!("{:02}", k + 1));
    if full { fb.text(ix + 12, iy + 60, 4, VALUE, &format!("SET {:02}", k + 1)); } else { fb.text(ix + 12, iy + 60, 3, DIM, "EMPTY"); }
    match &s.morph {
        Some(m) if m.target == k => {
            fb.text(ix + 12, iy + ih - 40, 3, CYAN, &format!("{} {:.0}%", if m.glide.is_some() { "GLIDE" } else { "MORPH" }, m.amount * 100.0));
            let bw = iw - 24;
            fb.rect(ix + 12, iy + ih - 12, (m.amount.clamp(0.0, 1.0) * bw as f32) as usize, 6, CYAN);
        }
        _ => if loaded { fb.text(ix + 12, iy + ih - 40, 3, GREEN, "LOADED"); },
    }
}

/// The PATCHES panel: the selected patch's name, knobs, pages, buttons and which of
/// its 16 sets are stored (the last used one framed), and the keys.
fn draw_patch_panel(fb: &mut fb::Fb, v: &ProgView, progs: &Path, synthdefs: &Path, b: &Builds) {
    let x = browser::LIST_W + 16;
    let w = fb.w - x - 16;
    // the first time all of it, then down to the sets grid only (the key hints below don't change)
    fb.rect(browser::LIST_W, HEADER_H, fb.w - browser::LIST_W, if v.panel_drawn { 500 } else { fb.h - HEADER_H }, BG);
    let Some(def) = v.list.as_ref().and_then(|l| v.names.get(l.sel)) else {
        fb.text(x, HEADER_H + 24, 3, DIM, "NO PATCHES");
        return;
    };
    if let Some(p) = def.strip_prefix("piece:") { draw_piece_panel(fb, x, w, p); return; }
    let mut y = HEADER_H + 24;
    let name: String = pretty(def).chars().take(w / 30).collect();
    fb.text(x, y, 5, VALUE, &name);
    y += 48;
    fb.text(x, y, 2, DIM, def);
    y += 36;
    let say = |fb: &mut fb::Fb, y: &mut usize, col: u32, t: &str| { fb.text(x, *y, 2, col, &t.chars().take(w / 12).collect::<String>()); *y += 28; };
    if b.compiling.as_deref() == Some(def.as_str()) {
        say(fb, &mut y, CYAN, "COMPILING...");
        say(fb, &mut y, DIM, "A FEW SECONDS, SOUND KEEPS PLAYING");
        return;
    }
    if let Some(lines) = b.failure(def) {
        say(fb, &mut y, RED, "COMPILE FAILED");
        for l in lines.iter().take(9) { say(fb, &mut y, NAME, l); }
        say(fb, &mut y, DIM, "FIX THE .SCD, THEN A TRIES AGAIN");
        return;
    }
    match compile::status(&b.dirs, def) {
        compile::Status::New => {
            say(fb, &mut y, YELLOW, "NOT COMPILED YET");
            say(fb, &mut y, DIM, if b.dirs.can_compile() { "A COMPILES AND LOADS IT" } else { "NO SCLANG: CANNOT COMPILE" });
            return;
        }
        compile::Status::Changed => { say(fb, &mut y, YELLOW, "SOURCE CHANGED: A RECOMPILES"); }
        _ => {}
    }
    match synthdef::load(synthdefs, def) {
        Ok((_, layout)) => {
            let knobs = layout.knobs.iter().flatten().count();
            let pages = layout.knobs.len().div_ceil(16);
            fb.text(x, y, 2, NAME, &format!("{knobs} KNOBS  {pages} PAGE{}", if pages == 1 { "" } else { "S" }));
            y += 28;
            let b: Vec<String> = layout.buttons.iter().map(|b| b.name.trim_start_matches("t_").to_uppercase()).collect();
            let b = if b.is_empty() { "NO BUTTONS".to_string() } else { b.join(" ") };
            fb.text(x, y, 2, NAME, &b.chars().take(w / 12).collect::<String>());
        }
        Err(_) => { fb.text(x, y, 2, RED, "CANNOT READ"); y += 28; }
    }
    y += 48;
    let sets = programs::sets(progs, def);
    let last = programs::last_set(progs, def);
    let stored = sets.iter().filter(|&&x| x).count();
    fb.text(x, y, 2, NAME, &if stored == 0 { "NO SETS STORED".to_string() } else { format!("SETS {stored}/16") });
    y += 28;
    let c = 44;
    for k in 0..programs::COUNT {
        let (cx, cy) = (x + (k % 4) * (c + 8), y + (k / 4) * (c + 8));
        if last == Some(k) && sets[k] { fb.rect(cx - 3, cy - 3, c + 6, c + 6, GREEN); }
        fb.rect(cx, cy, c, c, if sets[k] { CYAN } else { CELL_EMPTY });
        fb.text(cx + 10, cy + 15, 2, if sets[k] { BG } else { DIM }, &format!("{:02}", k + 1));
    }
    let mut y = fb.h - 4 * 28 - 16;
    for line in ["D-PAD / KNOB 1  PICK", "A  LOAD    X  SETS", "L1 R1  PREV / NEXT", "B  CLOSE"] {
        fb.text(x, y, 2, DIM, line);
        y += 28;
    }
}

/// The panel for a picoterm piece: its name and the start of its text.
fn draw_piece_panel(fb: &mut fb::Fb, x: usize, w: usize, name: &str) {
    fb.rect(browser::LIST_W, HEADER_H, fb.w - browser::LIST_W, fb.h - HEADER_H, BG);
    let mut y = HEADER_H + 24;
    let score = name.strip_suffix(".strudel");
    fb.text(x, y, 5, VALUE, &score.unwrap_or(name).to_uppercase().chars().take(w / 30).collect::<String>());
    y += 48;
    fb.text(x, y, 2, DIM, if score.is_some() { "STRUDEL SCORE" } else { "PICOCALC PIECE" });
    y += 40;
    let text = std::fs::read_to_string(if score.is_some() { format!("{PIECES_DIR}/{name}") } else { format!("{PIECES_DIR}/{name}.txt") }).unwrap_or_default();
    let rows = (fb.h - 3 * 28 - 24 - y) / 24;
    for line in text.lines().take(rows) {
        let col = if line.starts_with("//") { DIM } else if line.starts_with("scene ") { YELLOW } else { NAME };
        fb.text(x, y, 2, col, &line.chars().take(w / 12).collect::<String>());
        y += 24;
    }
    let mut y = fb.h - 3 * 28 - 16;
    for line in ["A  OPEN ON THE PICOCALC", "D-PAD / KNOB 1  PICK", "B  CLOSE"] {
        fb.text(x, y, 2, DIM, line);
        y += 28;
    }
}

/// D-pad on PATCHES / SETS: move the selection. Returns the SETS cells to redraw.
fn nav(s: &mut State, code: u16) -> Vec<usize> {
    let Some(v) = s.view.as_mut() else { return vec![] };
    if let Some(l) = v.list.as_mut() {
        let moved = match code { input::DPAD_UP => l.step(-1), input::DPAD_DOWN => l.step(1), input::DPAD_LEFT => l.page(-1), input::DPAD_RIGHT => l.page(1), _ => false };
        if moved { v.moved = Instant::now(); }
        return vec![];
    }
    let (r, c) = (v.sel / 4, v.sel % 4);
    let sel = match code {
        input::DPAD_UP => r.saturating_sub(1) * 4 + c, input::DPAD_DOWN => (r + 1).min(3) * 4 + c,
        input::DPAD_LEFT => r * 4 + c.saturating_sub(1), input::DPAD_RIGHT => r * 4 + (c + 1).min(3), _ => v.sel,
    };
    if sel == v.sel { return vec![]; }
    let old = v.sel;
    v.sel = sel; v.armed = false;
    vec![old, sel]
}

/// The d-pad on the knob pages, tracker style (LSDJ, M8): the d-pad moves the cursor
/// (the first press only shows it); with A held (`edit`) left / right change the value
/// under it by one step and up / down by a big step (4 choices or 10%). X held makes
/// steps finer, as it does for knobs. Returns the cells to redraw and the param slot
/// whose value changed.
fn pad_edit(s: &mut State, code: u16, edit: bool) -> (Vec<usize>, Option<usize>) {
    let Some(k) = s.focus else { s.focus = Some(0); return (vec![0], None) };
    if edit {
        let slot = s.slot(k);
        let (dir, steps) = match code { input::DPAD_RIGHT => (1.0, 1), input::DPAD_LEFT => (-1.0, 1), input::DPAD_UP => (1.0, 5), input::DPAD_DOWN => (-1.0, 5), _ => return (vec![], None) };
        let discrete = s.params.get(slot).and_then(|p| p.as_ref()).is_some_and(|p| matches!(p.hint, Hint::Enum(_) | Hint::Int(..) | Hint::Dest | Hint::Scale | Hint::Step | Hint::Slot));
        let steps = if discrete && steps > 1 { 4 } else { steps };
        let fine = s.fine;
        let Some(old) = s.params.get(slot).and_then(|p| p.as_ref()).map(|p| p.value) else { return (vec![], None) };
        let mut v = old;
        for _ in 0..steps {
            if let Some(p) = s.params[slot].as_mut() { p.value = v; }
            match s.pad_value(slot, dir, fine) { Some(n) => v = n, None => break }
        }
        return set_cell(s, k, slot, old, v);
    }
    let (r, c) = (k / 4, k % 4);
    let n = match code {
        input::DPAD_UP => r.saturating_sub(1) * 4 + c, input::DPAD_DOWN => (r + 1).min(3) * 4 + c,
        input::DPAD_LEFT => r * 4 + c.saturating_sub(1), input::DPAD_RIGHT => r * 4 + (c + 1).min(3), _ => k,
    };
    s.focus = Some(n);
    if n == k { (vec![], None) } else { (vec![k, n], None) }
}

/// B held + A: the value under the cursor back to its default.
fn pad_reset(s: &mut State) -> (Vec<usize>, Option<usize>) {
    let Some(k) = s.focus else { return (vec![], None) };
    let slot = s.slot(k);
    let Some((old, d)) = s.params.get(slot).and_then(|p| p.as_ref()).map(|p| (p.value, p.default)) else { return (vec![], None) };
    set_cell(s, k, slot, old, d)
}

fn set_cell(s: &mut State, k: usize, slot: usize, old: f32, v: f32) -> (Vec<usize>, Option<usize>) {
    let Some(p) = s.params[slot].as_mut() else { return (vec![], None) };
    p.value = v;
    if v == old { return (vec![k], None); }
    p.dirty = true;
    s.knobs[k].picked = false; // a controller knob picks the value up again
    (vec![k], Some(slot))
}

/// After a knob or the d-pad changed param `slot`: what else follows from it.
#[allow(clippy::too_many_arguments)]
fn param_changed(s: &State, slot: usize, spawn: bool, node: i32, send: &dyn Fn(Vec<u8>), outs: &Mutex<midiio::Outs>,
                 clock_running: &mut bool, sys_dirty: &mut Option<Instant>, header_dirty: &mut bool, cells_dirty: &mut [bool; 16]) {
    let Some(p) = s.params.get(slot).and_then(|p| p.as_ref()) else { return };
    let name = p.name.as_str();
    if matches!(p.hint, Hint::Scale | Hint::Step) { *cells_dirty = [true; 16]; } // notes shown elsewhere depend on it
    if name.starts_with("sys_") {
        *sys_dirty = Some(Instant::now());
        if name == "sys_level" && spawn { send(osc::msg("/n_set", &[Arg::I(MASTER_NODE), Arg::S("gain"), Arg::F(level_gain(s))])); }
        if name == "sys_clock" { send(osc::msg("/n_set", &[Arg::I(node), Arg::S("ext"), Arg::F(s.choice("sys_clock", 2) as f32)])); *header_dirty = true; }
        if name == "sys_clkout" && s.choice("sys_clkout", 2) == 0 && *clock_running { outs.lock().unwrap().send(&[midiio::STOP]); *clock_running = false; }
    }
}

// ---- patch / program operations ---------------------------------------------

/// Load a patch and swap the running synth to it (new node after the old, old freed,
/// in one bundle as the /d_load completion). Values come from `carry` by name.
fn swap(s: &mut State, dir: &Path, name: &str, carry: &[(String, f32)], node: &mut i32, send: &dyn Fn(Vec<u8>), now: Instant) -> Result<(), String> {
    let (sd, layout) = synthdef::load(dir, name)?;
    let score = s.take_score();
    let on_score = s.page.checked_sub(s.params.len() / 16);
    let old_names: Vec<Option<String>> = s.params.iter().map(|p| p.as_ref().map(|p| p.name.clone())).collect();
    let patch_pages = layout.knobs.len().div_ceil(16);
    s.params = build_params(layout.knobs, carry, now);
    s.offs = vec![0.0; s.params.len()];
    s.music = layout.music; s.titles = page_titles(&layout.titles, patch_pages); s.step = None; s.seq = None;
    s.buttons = build_buttons(layout.buttons, &s.buttons, true);
    for b in s.buttons.iter_mut().filter(|b| b.map.mode == Mode::Toggle && b.map.name != "play") {
        if let Some(v) = find(carry, &b.map.name) { b.on = v > 0.5; }
    }
    s.def = sd.name.clone();
    let first = s.params.len() / 16;
    s.put_score(score);
    s.page = on_score.map_or(s.page, |i| first + i).min(s.pages - 1);
    for k in 0..16 { // a knob keeps control only if its slot shows the same control
        let slot = s.slot(k);
        let same = on_score.is_some() || old_names.get(slot).cloned().flatten() == s.params.get(slot).and_then(|p| p.as_ref()).map(|p| p.name.clone());
        if !same { s.knobs[k].picked = false; }
    }
    let new_node = if *node == 3000 { 3001 } else { 3000 };
    let done = osc::bundle(&[osc::msg("/s_new", &synth_args(s, &s.def, new_node, 3, *node)), osc::msg("/n_free", &[Arg::I(*node)])]);
    let path = dir.join(format!("{name}.scsyndef"));
    send(osc::msg("/d_load", &[Arg::S(&path.to_string_lossy()), Arg::B(&done)]));
    println!("reloaded {} -> node {new_node}: {}; buttons: {}", s.def,
        s.params.iter().map(|p| p.as_ref().map_or("-", |p| p.name.as_str())).collect::<Vec<_>>().join(" "), button_names(s));
    *node = new_node;
    Ok(())
}

/// Set values by name; toggles too (sent at once). Knob values go out with the next send pass.
fn apply_values(s: &mut State, values: &[(String, f32)], node: i32, send: &dyn Fn(Vec<u8>)) {
    for p in s.params.iter_mut().flatten().filter(|p| !p.name.starts_with("sys_") && p.score.is_none()) {
        if let Some(v) = find(values, &p.name) { if v != p.value { p.value = v; p.dirty = true; } }
    }
    for b in s.buttons.iter_mut().filter(|b| b.map.mode == Mode::Toggle && b.map.name != "play") {
        if let Some(v) = find(values, &b.map.name) {
            if (v > 0.5) != b.on { b.on = v > 0.5; send(osc::msg("/n_set", &[Arg::I(node), Arg::S(&b.map.name), Arg::F(b.on as i32 as f32)])); }
        }
    }
}

/// The morph's mix of `from` and `to` at its amount; toggle buttons switch halfway.
fn morph_values(m: &Morph, toggles: &[String]) -> Vec<(String, f32)> {
    let a = m.amount.clamp(0.0, 1.0);
    m.to.values.iter().filter_map(|(n, t)| {
        let f = find(&m.from, n)?;
        Some((n.clone(), if toggles.contains(n) { if a >= 0.5 { *t } else { f } } else { f + (t - f) * a }))
    }).collect()
}

fn toggles(s: &State) -> Vec<String> { s.buttons.iter().filter(|b| b.map.mode == Mode::Toggle).map(|b| b.map.name.clone()).collect() }

/// Play `def` with `values`: same patch = set the values; another patch = swap to it
/// (needs --spawn), the SYS page kept.
fn switch_to(s: &mut State, def: &str, values: &[(String, f32)], dir: &Path, node: &mut i32, send: &dyn Fn(Vec<u8>), spawn: bool, now: Instant) -> bool {
    if def == s.def {
        apply_values(s, values, *node, send);
    } else if spawn {
        let _ = std::fs::write(PATCH_FILE, format!("{def}\n"));
        let mut carry = values.to_vec();
        carry.extend(s.params.iter().flatten().filter(|q| q.name.starts_with("sys_")).map(|q| (q.name.clone(), q.value)));
        if let Err(e) = swap(s, dir, def, &carry, node, send, now) { eprintln!("{def}: {e}"); return false; }
    } else { eprintln!("{def}: switching patches needs --spawn"); return false; }
    s.unpick();
    s.morph = None;
    true
}

/// Set n of the playing patch.
fn load_set(s: &mut State, n: usize, progs: &Path, dir: &Path, node: &mut i32, send: &dyn Fn(Vec<u8>), spawn: bool, now: Instant) -> bool {
    let def = s.def.clone();
    let Some(prog) = programs::load(progs, &def, n) else { println!("set {:02}: empty", n + 1); return false };
    if !switch_to(s, &def, &prog.values, dir, node, send, spawn, now) { return false; }
    s.program = Some(n);
    let _ = programs::set_last(progs, &def, n);
    println!("{def} set {:02} loaded", n + 1);
    true
}

/// Patch `def` with its last used set (else its first stored set, else its defaults).
fn load_patch(s: &mut State, def: &str, progs: &Path, dir: &Path, node: &mut i32, send: &dyn Fn(Vec<u8>), spawn: bool, now: Instant) -> bool {
    let stored = programs::sets(progs, def);
    let n = programs::last_set(progs, def).filter(|&n| stored[n]).or_else(|| stored.iter().position(|&x| x));
    let values = n.and_then(|n| programs::load(progs, def, n)).map(|x| x.values).unwrap_or_default();
    if !switch_to(s, def, &values, dir, node, send, spawn, now) { return false; }
    s.program = n;
    let _ = programs::set_last_patch(progs, def);
    println!("patch {def} loaded, set {}", n.map_or("--".into(), |n| format!("{:02}", n + 1)));
    true
}

/// Recording: a 2-channel 24-bit WAV of the main output, written by scsynth (DiskOut in
/// the bc_rec def, after everything else in the root group).
fn rec_start(dir: &Path, send: &dyn Fn(Vec<u8>)) -> Option<String> {
    let _ = std::fs::create_dir_all(dir);
    let n = (1..1000).find(|n| !dir.join(format!("rec-{n:03}.wav")).exists())?;
    let path = dir.join(format!("rec-{n:03}.wav")).to_string_lossy().into_owned();
    let start = osc::msg("/s_new", &[Arg::S("bc_rec"), Arg::I(REC_NODE), Arg::I(1), Arg::I(0), Arg::S("buf"), Arg::F(REC_BUF as f32)]);
    let write = osc::msg("/b_write", &[Arg::I(REC_BUF), Arg::S(&path), Arg::S("wav"), Arg::S("int24"), Arg::I(0), Arg::I(0), Arg::I(1), Arg::B(&start)]);
    send(osc::msg("/b_alloc", &[Arg::I(REC_BUF), Arg::I(65536), Arg::I(2), Arg::B(&write)]));
    println!("recording {path}");
    Some(path)
}

fn rec_stop(send: &dyn Fn(Vec<u8>)) {
    send(osc::msg("/n_free", &[Arg::I(REC_NODE)]));
    let free = osc::msg("/b_free", &[Arg::I(REC_BUF)]);
    send(osc::msg("/b_close", &[Arg::I(REC_BUF), Arg::B(&free)]));
    println!("recording stopped");
}

fn load_system(progs: &Path) -> Vec<(String, f32)> {
    std::fs::read_to_string(progs.join("system.txt")).ok().and_then(|t| programs::parse(&t)).map(|p| p.values).unwrap_or_default()
}

fn save_system(s: &State, progs: &Path) {
    let values: Vec<(String, f32)> = s.params.iter().flatten().filter(|p| p.name.starts_with("sys_")).map(|p| (p.name.clone(), p.value)).collect();
    let _ = std::fs::create_dir_all(progs);
    let _ = std::fs::write(progs.join("system.txt"), programs::format(&programs::Program { def: "system".into(), values }));
}

/// System volume (the Brick's volume buttons): the codec's hardware "digital volume",
/// 0..63, inverted (0 = loudest), the control NextUI uses. jackd writes to the hardware
/// directly, so NextUI's volume keys do nothing while BrickCollider runs; bcknobs
/// handles them itself and starts from whatever level the codec has.
fn read_hw_volume() -> Option<i32> {
    let out = std::process::Command::new("amixer").args(["-c", "0", "cget", "name=digital volume"]).output().ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    text.lines().find_map(|l| l.trim().strip_prefix(": values=")).and_then(|v| v.trim().parse().ok())
}
fn hw_percent(raw: i32) -> i32 { ((63 - raw.clamp(0, 63)) as f32 * 100.0 / 63.0).round() as i32 }
fn apply_hw_volume(raw: i32) {
    std::thread::spawn(move || {
        let _ = std::process::Command::new("amixer").args(["-q", "-c", "0", "cset", "name=digital volume", &raw.to_string()])
            .stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).status();
    });
}

/// Instrument level (SYS LEVEL, dB) as a gain for bc_master; the lowest value is off.
fn level_gain(s: &State) -> f32 {
    let db = LEVEL_LO as f32 + s.get("sys_level").clamp(0.0, 1.0) * (LEVEL_HI - LEVEL_LO) as f32;
    if db <= LEVEL_LO as f32 + 0.5 { 0.0 } else { 10f32.powf(db / 20.0) }
}
fn master_new(s: &State) -> Vec<u8> {
    osc::msg("/s_new", &[Arg::S("bc_master"), Arg::I(MASTER_NODE), Arg::I(1), Arg::I(0), Arg::S("gain"), Arg::F(level_gain(s))])
}

fn set_play(s: &mut State, on: bool, node: i32, send: &dyn Fn(Vec<u8>)) {
    if let Some(b) = s.buttons.iter_mut().find(|b| b.map.name == "play") {
        if b.on != on { b.on = on; send(osc::msg("/n_set", &[Arg::I(node), Arg::S("play"), Arg::F(on as i32 as f32)])); }
    }
}

fn main() {
    let mut def = "bc_perf".to_string(); let mut spawn = false; let mut display = false;
    let mut node = 3000i32; let mut port = 57110u16; let mut dev: Option<String> = None;
    let mut synthdefs: Option<PathBuf> = None; let mut progs: Option<PathBuf> = None;
    let mut want = "picope".to_string();
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--def" => def = it.next().unwrap_or(def),
            "--spawn" => spawn = true,
            "--display" => display = true,
            "--node" => node = it.next().and_then(|v| v.parse().ok()).unwrap_or(node),
            "--port" => port = it.next().and_then(|v| v.parse().ok()).unwrap_or(port),
            "--dev" => dev = it.next(),
            "--controller" => want = it.next().unwrap_or(want),
            "--synthdefs" => synthdefs = it.next().map(PathBuf::from),
            "--programs" => progs = it.next().map(PathBuf::from),
            "--stamp" => { // CI: mark the patches compiled into <bundle>/synthdefs as built from <bundle>/patches
                let b = PathBuf::from(it.next().unwrap_or_else(|| ".".into()));
                println!("stamped {} patch(es)", compile::stamp_all(&compile::Dirs::new(&b, &b.join("synthdefs"))));
                std::process::exit(0);
            }
            _ => { eprintln!("usage: bcknobs [--def NAME] [--spawn] [--display] [--node N] [--port N] [--dev PATH] [--controller ID] [--synthdefs DIR] [--programs DIR] | --stamp BUNDLE"); std::process::exit(2); }
        }
    }
    // default: <bundle>/synthdefs, the binary living in <bundle>/bin
    let synthdefs = synthdefs.unwrap_or_else(|| {
        std::env::current_exe().ok().and_then(|e| Some(e.parent()?.parent()?.join("synthdefs"))).unwrap_or_else(|| "synthdefs".into())
    });
    let bundle = synthdefs.parent().map(Path::to_path_buf).unwrap_or_else(|| ".".into());
    let progs = progs.unwrap_or_else(|| bundle.join("programs"));
    let recs = bundle.join("recordings");
    // sets by patch name (older slot folders are moved over once)
    if let Err(e) = programs::migrate(&progs) { eprintln!("programs: {e}"); }
    // resume the last used patch and its set (with --spawn)
    let system = load_system(&progs);
    let mut start_values = system.clone();
    if let Some(d) = programs::last_patch(&progs).filter(|d| spawn && synthdefs.join(format!("{d}.scsyndef")).exists()) { def = d; }
    let start_set = programs::last_set(&progs, &def).filter(|&n| programs::load(&progs, &def, n).is_some());
    if let Some(prog) = start_set.and_then(|n| programs::load(&progs, &def, n)) { start_values.extend(prog.values); }
    let (sd, layout) = synthdef::load(&synthdefs, &def).unwrap_or_else(|e| { eprintln!("{e}"); std::process::exit(1) });
    let now = Instant::now();
    let patch_pages = layout.knobs.len().div_ceil(16);
    let params = build_params(layout.knobs, &start_values, now);
    let mut s = State {
        def: sd.name.clone(), offs: vec![0.0; params.len()], pages: params.len().div_ceil(16), params,
        knobs: [Knob::default(); 16], buttons: build_buttons(layout.buttons, &[], spawn), page: 0,
        midi: None, music: layout.music, titles: page_titles(&layout.titles, patch_pages), step: None, seq: None,
        view: None, program: None, morph: None, fine: false, rec: None, vol_shown: None, hw_vol: None,
        focus: None, score: 0, parts: None, part_next: None, only_score: false,
        builds: Builds { dirs: compile::Dirs::new(&bundle, &synthdefs), compiling: None, then_load: None, failed: HashMap::new() },
    };
    s.program = start_set;
    for b in s.buttons.iter_mut().filter(|b| b.map.mode == Mode::Toggle && b.map.name != "play") {
        if let Some(v) = find(&start_values, &b.map.name) { b.on = v > 0.5; }
    }
    println!("patch {}, set {}", s.def, s.program.map_or("--".into(), |n| format!("{:02}", n + 1)));
    if display { s.hw_vol = read_hw_volume(); }
    let names: Vec<&str> = s.params.iter().map(|p| p.as_ref().map_or("-", |p| p.name.as_str())).collect();
    println!("bcknobs: {} -> udp 127.0.0.1:{port} node {node}; {} page(s): {}; buttons: {}", s.def, s.pages, names.join(" "), button_names(&s));

    let sock = UdpSocket::bind("127.0.0.1:0").expect("udp bind");
    let target = format!("127.0.0.1:{port}");
    let reply_sock = sock.try_clone().expect("udp clone");
    let send = |m: Vec<u8>| { let _ = sock.send_to(&m, &target); };
    if spawn {
        // scsynth on its own has only the root group 0: make the default group 1
        send(osc::msg("/g_new", &[Arg::I(1), Arg::I(0), Arg::I(0)]));
        send(osc::msg("/s_new", &synth_args(&s, &s.def, node, 0, 1)));
        send(master_new(&s));
        // a bc_master left by an earlier run keeps its place: give it this run's level
        send(osc::msg("/n_set", &[Arg::I(MASTER_NODE), Arg::S("gain"), Arg::F(level_gain(&s))]));
        println!("spawned {} as node {node}", s.def);
    }

    let mut node = node;
    if spawn {
        let _ = std::fs::create_dir_all("/tmp/brickcollider");
        let _ = std::fs::write(PATCH_FILE, format!("{def}\n"));
    }
    let mut watched = watch_key(&synthdefs, &def);
    let mut last_watch = Instant::now();

    let mut cc_to_knob = [usize::MAX; 32];
    for (k, &cc) in KNOB_CC.iter().enumerate() { cc_to_knob[cc as usize] = k; }

    let (tx, rx) = mpsc::channel::<Ev>();
    let outs: Arc<Mutex<midiio::Outs>> = Arc::default();
    { let (tx, outs) = (tx.clone(), outs.clone()); std::thread::spawn(move || midi_scanner(dev, want, outs, tx)); }
    let (clk_tx, clk_rx) = mpsc::channel::<Duration>();
    { let outs = outs.clone(); std::thread::spawn(move || clock_thread(clk_rx, outs)); }
    // replies from scsynth (after /notify 1): /step /seq <node> <id> <index>, /clk, /note
    send(osc::msg("/notify", &[Arg::I(1)]));
    { let tx = tx.clone(); std::thread::spawn(move || {
        let mut buf = [0u8; 1024];
        while let Ok(n) = reply_sock.recv(&mut buf) {
            let m = &buf[..n];
            let ev = if let Some(v) = osc::parse_floats(m, "/step") { v.last().map(|i| Ev::Mark(Mark::Step, i.max(0.0) as usize)) }
                else if let Some(v) = osc::parse_floats(m, "/seq") { v.last().map(|i| Ev::Mark(Mark::Seq, i.max(0.0) as usize)) }
                else if let Some(v) = osc::parse_floats(m, "/clk") { Some(Ev::Clk(v.last().is_some_and(|p| *p > 0.5))) }
                else if osc::is_fail(m, "/n_query") { Some(Ev::Lost) }
                else { osc::parse_floats(m, "/note").map(|v| Ev::Note(v.into_iter().skip(2).collect())) };
            if let Some(ev) = ev { if tx.send(ev).is_err() { return; } }
        }
    }); }

    let mut fbuf = None;
    if display {
        match fb::Fb::open() { Ok(f) => fbuf = Some(f), Err(e) => eprintln!("display: /dev/fb0: {e}") }
        // volume keys can come from the keyboard device too (duplicates are dropped below)
        if let Some(path) = input::find("sunxi-keyboard") {
            let tx = tx.clone();
            std::thread::spawn(move || {
                let _ = input::run(&path, |c, v| { if c == input::KEY_VOLUMEUP || c == input::KEY_VOLUMEDOWN { let _ = tx.send(Ev::Pad(c, v)); } });
            });
        }
        if let Some(path) = input::find("TRIMUI Player1").or_else(|| Some("/dev/input/event3".into())) {
            let tx = tx.clone();
            std::thread::spawn(move || {
                if let Err(e) = input::run(&path, |c, v| { let _ = tx.send(Ev::Pad(c, v)); }) { eprintln!("buttons: {path}: {e}"); }
            });
        }
    }
    let tx = tx; // kept: compile threads report back on it

    let mut header_dirty = true; let mut cells_dirty = [true; 16];
    let mut last_draw = Instant::now() - DRAW_INTERVAL;
    let (mut select, mut start) = (false, false);
    let mut combo = false; // START went down while SELECT was held: SELECT's release isn't a tap
    let mut parser = midi::Midi14::new();
    let mut midi_ev: Vec<midi::Ev> = Vec::new();
    let mut last_bytes = Instant::now();
    let verbose = std::env::var_os("BCKNOBS_VERBOSE").is_some();
    let mut modu: Vec<mods::Mod> = (0..MODS).map(|i| mods::Mod::new(0x9E37_79B9u32.wrapping_mul(i as u32 + 1))).collect();
    let mut last_mod = Instant::now();
    let mut sys_dirty: Option<Instant> = None;
    let mut ext_count: u32 = 0;
    let mut last_clk: Option<Instant> = None;
    let mut clock_running = false;
    let mut note_offs: Vec<(Instant, u8, u8)> = Vec::new();
    let mut last_status = Instant::now();
    let mut last_sliders = Instant::now();
    let mut sliders_text = String::new(); // the sliders file as last read
    let mut score_mix = ScoreMix::default();
    let mut mix_text = String::new(); // the mix file as last read
    let mut mix_node = 0; // the synth that got it: another one needs it again
    let mut mixer_failed = String::new(); // the piece whose mixer couldn't be loaded
    let mut pending: Vec<(usize, f32)> = Vec::new();
    // watchdog: ask scsynth about our node every second; if it's gone, start it again
    let mut last_query = Instant::now();
    let mut last_spawn = Instant::now();
    let mut last_node = node;
    let mut last_glide = Instant::now();
    let mut last_vol = Instant::now() - Duration::from_secs(1);
    let mut dpad: Option<(u16, Instant)> = None; // d-pad held: repeat
    let (mut a_held, mut b_held) = (false, false); // on the knob pages: A = edit, B + A = reset
    let mut combo_start = false; // START went down with SELECT or on PATCHES / SETS: no play on release
    let mut src_seen = (None, None, String::new()); // mtimes of the .scd and .map of the patch to play, and its name

    loop {
        match rx.recv_timeout(Duration::from_millis(5)) {
            Ok(Ev::Bytes(bytes)) => {
                for b in bytes { parser.feed(b, &mut midi_ev); }
                last_bytes = Instant::now();
            }
            Ok(Ev::Realtime(b)) => {
                if s.choice("sys_clock", 2) == 1 {
                    match b {
                        midiio::CLOCK => {
                            if ext_count % 6 == 0 { send(osc::msg("/n_set", &[Arg::I(node), Arg::S("t_clk"), Arg::F(1.0)])); }
                            ext_count = ext_count.wrapping_add(1);
                        }
                        midiio::START => { ext_count = 0; set_play(&mut s, true, node, &send); header_dirty = true; }
                        midiio::CONTINUE => { set_play(&mut s, true, node, &send); header_dirty = true; }
                        midiio::STOP => { set_play(&mut s, false, node, &send); header_dirty = true; }
                        _ => {}
                    }
                }
            }
            Ok(Ev::Clk(playing)) => {
                let now = Instant::now();
                if playing && s.choice("sys_clkout", 2) == 1 && s.choice("sys_clock", 2) == 0 {
                    if !clock_running { outs.lock().unwrap().send(&[midiio::START]); clock_running = true; }
                    let iv = last_clk.map(|t| now.duration_since(t)).filter(|d| *d < Duration::from_secs(1)).unwrap_or(Duration::from_millis(125));
                    let _ = clk_tx.send(iv);
                }
                last_clk = Some(now);
            }
            Ok(Ev::Note(v)) => {
                if s.choice("sys_notes", 2) == 1 && v.len() >= 7 {
                    let ti = v[0] as usize;
                    let ch = if ti == 3 { 9 } else { ti as u8 };
                    let nv = (v[4] as usize).clamp(1, 3);
                    let len = Duration::from_secs_f32(v[5].clamp(0.02, 4.0));
                    let vel = v[6].clamp(1.0, 127.0) as u8;
                    let mut o = outs.lock().unwrap();
                    if o.any() {
                        if ch != 9 { o.send(&midiio::bend(ch, v[1] - v[1].round())); }
                        let now = Instant::now();
                        for m in &v[1..1 + nv] {
                            let note = m.round().clamp(0.0, 127.0) as u8;
                            if let Some(i) = note_offs.iter().position(|&(_, c, n)| c == ch && n == note) { note_offs.remove(i); o.send(&midiio::note_off(ch, note)); }
                            o.send(&midiio::note_on(ch, note, vel));
                            note_offs.push((now + len, ch, note));
                        }
                    }
                }
            }
            Ok(Ev::Compiled(name, out)) => {
                s.builds.compiling = None;
                let then = s.builds.then_load.take_if(|(n, _)| *n == name);
                let then_some = then.is_some();
                if out.ok {
                    s.builds.failed.remove(&name);
                    println!("compiled {name} in {:.1} s", out.secs);
                    if let Some((d, show_sets)) = then {
                        if load_patch(&mut s, &d, &progs, &synthdefs, &mut node, &send, spawn, Instant::now()) {
                            watched = watch_key(&synthdefs, &s.def); save_system(&s, &progs);
                            if show_sets && s.view.is_some() { s.view = Some(ProgView::new(&s, &progs, &synthdefs, false)); cells_dirty = [true; 16]; }
                        }
                    } else if name == s.def { watched.1 = None; } // the playing patch: reload it on the next watch tick
                } else {
                    eprintln!("compile {name} failed ({:.1} s): {}", out.secs, out.lines.join(" | "));
                    if let Some(h) = compile::hash(&s.builds.dirs, &name) { s.builds.failed.insert(name.clone(), (h, out.lines)); }
                }
                let def = s.def.clone();
                let follow = then_some;
                if let Some(v) = s.view.as_mut() { v.retag(&progs, &def, &s.builds, v.patches && follow); }
                header_dirty = true;
            }
            Ok(Ev::Lost) => {
                // not right after a spawn or patch swap: the new node may not exist yet
                if spawn && last_spawn.elapsed() > Duration::from_secs(3) {
                    last_spawn = Instant::now();
                    send(osc::msg("/g_new", &[Arg::I(1), Arg::I(0), Arg::I(0)]));
                    send(osc::msg("/s_new", &synth_args(&s, &s.def, node, 0, 1)));
                    send(master_new(&s)); // fails harmlessly if it is still there
                    println!("synth node {node} missing: started {} again", s.def);
                }
            }
            Ok(Ev::Mark(m, i)) => {
                let cur = if m == Mark::Step { s.step } else { s.seq };
                if cur != Some(i) {
                    if s.view.is_none() {
                        for slot in [cur.and_then(|c| s.mark_slot(m, c)), s.mark_slot(m, i)].into_iter().flatten() {
                            if slot / 16 == s.page { cells_dirty[slot % 16] = true; }
                        }
                    }
                    if m == Mark::Step { s.step = Some(i) } else { s.seq = Some(i) }
                }
            }
            Ok(Ev::Midi(d)) => {
                println!("{}", d.as_deref().map_or("MIDI disconnected".into(), |d| format!("MIDI {d}")));
                s.midi = d; s.knobs = [Knob::default(); 16]; parser = midi::Midi14::new();
                header_dirty = true; cells_dirty = [true; 16];
            }
            Ok(Ev::Pad(code, value)) => {
                let down = value != 0;
                let mut tap_select = false;
                // SELECT held on the knob pages (the "shift" of trackers): A / B / X / Y are
                // the patch's buttons 1-4 (held live, so hold buttons work), left / right
                // switch pages
                if select && s.view.is_none() && value != 2 {
                    let b = match code { input::BTN_A => Some(0u8), input::BTN_B => Some(1), input::BTN_X => Some(2), input::BTN_Y => Some(3), _ => None };
                    if let Some(b) = b { combo = true; midi_ev.push(midi::Ev::Button(b, down)); continue; }
                    if (code == input::DPAD_LEFT || code == input::DPAD_RIGHT) && down && s.pages > 1 {
                        combo = true;
                        s.turn_page(code == input::DPAD_RIGHT);
                        header_dirty = true; cells_dirty = [true; 16];
                        continue;
                    }
                }
                match code {
                    input::BTN_SELECT if value != 2 => { if down { combo = false } else if !combo { tap_select = true } select = down; }
                    input::BTN_START => { start = down; if down { combo_start = select || s.view.is_some(); } if down && select { combo = true } }
                    input::BTN_X if value != 2 && s.view.is_some() => {
                        if down { // PROGRAMS: switch grid
                            // PATCHES and SETS; with a score open PARTS, PATCHES, SETS
                            let (patches, parts) = (s.view.as_ref().is_some_and(|v| v.patches), s.parts_shown());
                            let generic = patches || (s.view.as_ref().is_some_and(|v| v.generic) && s.parts.is_none());
                            let to_patches = parts || !(patches || (s.def == SCORE_PATCH && s.parts.is_some()));
                            s.view = Some(ProgView { generic: generic && !to_patches, ..ProgView::new(&s, &progs, &synthdefs, to_patches) });
                            if s.morph.as_ref().is_some_and(|m| m.glide.is_none()) { s.morph = None; }
                            header_dirty = true; cells_dirty = [true; 16];
                        }
                        continue;
                    }
                    input::BTN_X if value != 2 => { if s.fine != down { s.fine = down; s.unpick(); header_dirty = true; cells_dirty = [true; 16]; } }
                    _ => {}
                }
                if select && start {
                    println!("quit (SELECT+START)");
                    if s.rec.is_some() { rec_stop(&send); }
                    if clock_running { outs.lock().unwrap().send(&[midiio::STOP]); }
                    send(osc::msg("/n_free", &[Arg::I(node)]));
                    send(osc::msg("/n_free", &[Arg::I(MASTER_NODE)]));
                    if let Some(f) = fbuf.as_mut() { f.rect(0, 0, f.w, f.h, 0xFF000000); f.flush(); }
                    std::process::exit(0);
                }
                if (code == input::KEY_VOLUMEUP || code == input::KEY_VOLUMEDOWN) && value != 0 {
                    // the same press may arrive from two devices: one step per 40 ms
                    if last_vol.elapsed() >= Duration::from_millis(40) {
                        last_vol = Instant::now();
                        if s.hw_vol.is_none() { s.hw_vol = read_hw_volume(); }
                        // 3 raw steps per press: about 21 steps from silent to full
                        let raw = (s.hw_vol.unwrap_or(13) + if code == input::KEY_VOLUMEUP { -3 } else { 3 }).clamp(0, 63);
                        s.hw_vol = Some(raw);
                        apply_hw_volume(raw);
                        println!("system volume {}", hw_percent(raw));
                        s.vol_shown = Some(Instant::now());
                        header_dirty = true;
                    }
                    continue;
                }
                if value == 2 { continue; } // autorepeat
                if code == input::BTN_Y && down { // record
                    if s.rec.take().is_some() { rec_stop(&send); } else if let Some(p) = rec_start(&recs, &send) { s.rec = Some((Instant::now(), p)); }
                    header_dirty = true;
                    continue;
                }
                if tap_select { // SELECT: open / close the PROGRAMS page
                    a_held = false; b_held = false;
                    s.view = match s.view { Some(_) => None, None => Some(ProgView::new(&s, &progs, &synthdefs, false)) };
                    if s.morph.as_ref().is_some_and(|m| m.glide.is_none()) { s.morph = None; }
                    s.unpick();
                    header_dirty = true; cells_dirty = [true; 16];
                    continue;
                }
                if let Some((sel, on_patches)) = s.view.as_ref().map(|v| (v.sel, v.patches)) {
                    if s.parts_shown() && down && matches!(code, input::BTN_A | input::BTN_START | input::BTN_L1 | input::BTN_R1) && !select {
                        let p = s.parts.clone().unwrap_or_default();
                        // L1 / R1: the part before or after the one that plays
                        let k = match code {
                            input::BTN_L1 => p.cur.checked_sub(2).filter(|&i| i >= p.first()).map(|i| i - p.first()),
                            input::BTN_R1 => Some(p.cur - p.first().min(p.cur)).filter(|&k| k < PART_CELLS),
                            _ => Some(sel),
                        };
                        let cell = k.and_then(|k| p.cell(k).map(|(n, scene, _)| (k, n, scene.to_string())));
                        let armed = s.view.as_ref().is_some_and(|v| v.armed);
                        if let Some((k, n, scene)) = cell {
                            if code == input::BTN_START {
                                if armed {
                                    let list = score_mix.store(&s);
                                    tell_picoterm("/picoterm/mix", &[Arg::S(&scene), Arg::S(&list)]);
                                    println!("mix kept for scene {scene}");
                                }
                                if let Some(v) = s.view.as_mut() { v.armed = !armed; }
                            } else {
                                if n > 0 { tell_picoterm("/picoterm/part", &[Arg::I(n as i32)]); } else { tell_picoterm("/picoterm/scene", &[Arg::S(&scene)]); }
                                s.part_next = Some(k).filter(|&k| !p.playing(k));
                                if let Some(v) = s.view.as_mut() { v.armed = false; v.sel = k; }
                            }
                        }
                        header_dirty = true; cells_dirty = [true; 16];
                        continue;
                    }
                    let mut target = None;            // SETS: set to load
                    let mut patch: Option<String> = None; // PATCHES: patch to load
                    let mut full = true;              // redraw the whole SETS grid
                    let n = programs::COUNT;
                    match code {
                        input::DPAD_UP | input::DPAD_DOWN | input::DPAD_LEFT | input::DPAD_RIGHT => {
                            dpad = down.then(|| (code, Instant::now() + DPAD_DELAY));
                            if down { for k in nav(&mut s, code) { cells_dirty[k] = true; } }
                            header_dirty = true;
                            continue;
                        }
                        input::BTN_A if down => {
                            if on_patches { patch = s.view.as_ref().and_then(|v| v.list.as_ref().map(|l| l.sel).and_then(|i| v.names.get(i).cloned())); }
                            else { target = Some(sel); }
                        }
                        input::BTN_B if down => {
                            if s.view.as_ref().is_some_and(|v| v.armed) { if let Some(v) = s.view.as_mut() { v.armed = false; } }
                            else { s.view = None; if s.morph.as_ref().is_some_and(|m| m.glide.is_none()) { s.morph = None; } }
                        }
                        input::BTN_START if down && !select && !on_patches => {
                            let armed = s.view.as_ref().is_some_and(|v| v.armed);
                            if !armed { if let Some(v) = s.view.as_mut() { v.armed = true; } }
                            else {
                                let def = s.def.clone();
                                match programs::save(&progs, &def, sel, &s.snapshot()).and_then(|_| programs::set_last(&progs, &def, sel)).and_then(|_| programs::set_last_patch(&progs, &def)) {
                                    Ok(()) => { println!("{def} set {:02} stored", sel + 1); s.program = Some(sel); s.morph = None; save_system(&s, &progs); }
                                    Err(e) => eprintln!("set {:02}: {e}", sel + 1),
                                }
                                s.view = Some(ProgView { sel, ..ProgView::new(&s, &progs, &synthdefs, false) });
                            }
                        }
                        input::BTN_L1 | input::BTN_R1 if down && on_patches => { // the previous / next patch, staying on the list
                            let names: Vec<String> = s.view.as_ref().map(|v| v.names.iter().filter(|d| !d.starts_with("piece:")).cloned().collect()).unwrap_or_default();
                            if !names.is_empty() {
                                let m = names.len();
                                let i = names.iter().position(|d| *d == s.def).unwrap_or(0);
                                patch = Some(names[if code == input::BTN_R1 { (i + 1) % m } else { (i + m - 1) % m }].clone());
                            }
                        }
                        input::BTN_L1 | input::BTN_R1 if down => {
                            let sets = s.view.as_ref().map(|v| v.sets.clone()).unwrap_or_default();
                            let from = s.morph.as_ref().map(|m| m.target).or(s.program).unwrap_or(sel);
                            let next = (1..=n).map(|d| if code == input::BTN_R1 { (from + d) % n } else { (from + n - d) % n })
                                .find(|&i| sets.get(i).copied().unwrap_or(false));
                            if let Some(t) = next {
                                match programs::load(&progs, &s.def, t) {
                                    Some(prog) if prog.def == s.def => {
                                        let secs = Hint::exp(s.get("sys_morph"), 0.5, 120.0);
                                        s.morph = Some(Morph { target: t, from: s.carry(), to: prog, amount: 0.0, start: None, glide: Some((Instant::now(), secs)) });
                                        s.unpick();
                                        println!("glide to set {:02} over {secs:.1} s", t + 1);
                                    }
                                    _ => target = Some(t),
                                }
                                if let Some(v) = s.view.as_mut() { v.sel = t; v.armed = false; }
                            }
                        }
                        _ => {}
                    }
                    // a piece: open it on the PicoCalc, and load bc_picoterm (the mixer that
                    // shows the piece's sound on the knobs) unless it's playing already;
                    // then close PROGRAMS so the knob pages show
                    let mut piece_open = false;
                    if let Some(p) = patch.as_deref().and_then(|d| d.strip_prefix("piece:")).map(str::to_string) {
                        open_piece(&p);
                        let _ = std::fs::write(PIECE_OPEN, &p); // tag it now; picoterm writes the same
                        let has = |m: &str| s.view.as_ref().is_some_and(|v| v.names.iter().any(|d| d == m));
                        let mixer = if has(mixer_for(&p)) { mixer_for(&p) } else { PIECE_PATCH };
                        let has_mixer = has(mixer);
                        patch = (has_mixer && s.def != mixer).then(|| mixer.to_string());
                        piece_open = has_mixer;
                        if !has_mixer {
                            let def = s.def.clone();
                            if let Some(v) = s.view.as_mut() { v.retag(&progs, &def, &s.builds, false); }
                            full = false;
                        }
                    }
                    // a patch whose source is new, changed or failed: compile it first, load when done
                    if let Some(d) = patch.take() {
                        let st = compile::status(&s.builds.dirs, &d);
                        let needs = st == compile::Status::New || st == compile::Status::Changed || s.builds.failure(&d).is_some();
                        if needs && s.builds.dirs.can_compile() {
                            if s.builds.compiling.as_deref() == Some(d.as_str()) || s.builds.start(&d, &tx) { s.builds.then_load = Some((d, code == input::BTN_A && !piece_open)); }
                            else { println!("busy compiling {}", s.builds.compiling.as_deref().unwrap_or("")); }
                            let def = s.def.clone();
                            if let Some(v) = s.view.as_mut() { v.retag(&progs, &def, &s.builds, false); }
                            full = false;
                        } else if st == compile::Status::New { eprintln!("{d}: not compiled and no sclang"); }
                        else { patch = Some(d); }
                    }
                    if let Some(d) = patch {
                        let ok = load_patch(&mut s, &d, &progs, &synthdefs, &mut node, &send, spawn, Instant::now());
                        if ok { watched = watch_key(&synthdefs, &s.def); save_system(&s, &progs); }
                        if ok && code == input::BTN_A && !piece_open { s.view = Some(ProgView::new(&s, &progs, &synthdefs, false)); } // A: show its sets
                        else { let def = s.def.clone(); if let Some(v) = s.view.as_mut() { v.retag(&progs, &def, &s.builds, true); } full = false; }
                    }
                    if piece_open { s.view = None; full = true; }
                    if let Some(t) = target {
                        if load_set(&mut s, t, &progs, &synthdefs, &mut node, &send, spawn, Instant::now()) { save_system(&s, &progs); }
                        s.view = Some(ProgView { sel: t, ..ProgView::new(&s, &progs, &synthdefs, false) });
                    }
                    if s.view.is_none() { s.unpick(); }
                    header_dirty = true;
                    if full || s.view.as_ref().is_some_and(|v| !v.patches) { cells_dirty = [true; 16]; }
                    continue;
                }
                // without the controller, tracker style: the d-pad moves a cursor over the
                // cells; A held + arrows change its value (left / right small, up / down big);
                // B held + A resets it; START plays / stops
                match code {
                    input::DPAD_UP | input::DPAD_DOWN | input::DPAD_LEFT | input::DPAD_RIGHT => {
                        dpad = down.then(|| (code, Instant::now() + DPAD_DELAY));
                        if down {
                            let (cells, changed) = pad_edit(&mut s, code, a_held);
                            for k in cells { cells_dirty[k] = true; }
                            if let Some(slot) = changed { param_changed(&s, slot, spawn, node, &send, &outs, &mut clock_running, &mut sys_dirty, &mut header_dirty, &mut cells_dirty); }
                        }
                        continue;
                    }
                    input::BTN_A => {
                        a_held = down;
                        if down && b_held {
                            let (cells, changed) = pad_reset(&mut s);
                            for k in cells { cells_dirty[k] = true; }
                            if let Some(slot) = changed { param_changed(&s, slot, spawn, node, &send, &outs, &mut clock_running, &mut sys_dirty, &mut header_dirty, &mut cells_dirty); }
                        }
                        continue;
                    }
                    input::BTN_B => { b_held = down; continue; }
                    input::BTN_START if !down && !select && !combo_start => {
                        // the patch's play button (else button 1), as a press and release
                        let n = s.buttons.iter().find(|b| b.map.name == "play").map_or(1, |b| b.map.n);
                        midi_ev.push(midi::Ev::Button((n - 1) as u8, true)); midi_ev.push(midi::Ev::Button((n - 1) as u8, false));
                    }
                    input::BTN_L1 | input::BTN_R1 if down && s.pages > 1 => {
                        s.turn_page(code == input::BTN_R1);
                        header_dirty = true; cells_dirty = [true; 16];
                    }
                    _ => {}
                }
                if verbose { println!("pad {code} {value}"); }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
        if let Some((code, t)) = dpad {
            if Instant::now() >= t {
                if s.view.is_some() { for k in nav(&mut s, code) { cells_dirty[k] = true; } header_dirty = true; }
                else {
                    let (cells, changed) = pad_edit(&mut s, code, a_held);
                    for k in cells { cells_dirty[k] = true; }
                    if let Some(slot) = changed { param_changed(&s, slot, spawn, node, &send, &outs, &mut clock_running, &mut sys_dirty, &mut header_dirty, &mut cells_dirty); }
                }
                dpad = Some((code, Instant::now() + DPAD_REPEAT));
            }
        }
        if parser.has_pending() && last_bytes.elapsed() >= Duration::from_millis(4) { parser.flush(&mut midi_ev); }
        for e in midi_ev.drain(..) {
            match e {
                midi::Ev::Knob(cc, raw) => {
                    let k = cc_to_knob[cc as usize];
                    if k == usize::MAX { continue; }
                    let slot = s.slot(k);
                    let mut kn = s.knobs[k];
                    if let Some(prev) = kn.raw { if prev.abs_diff(raw) < DEADBAND { continue; } }
                    let pos = raw as f32 / 16383.0;
                    if s.view.as_ref().is_some_and(|v| v.patches) { // PATCHES: knob 1 scrolls the list
                        if let Some(v) = s.view.as_mut() {
                            if let Some(l) = v.list.as_mut() { if k == 0 && l.scrub(pos) { v.moved = Instant::now(); header_dirty = true; } }
                        }
                        s.knobs[k].raw = Some(raw);
                        continue;
                    }
                    if s.parts_shown() { s.knobs[k].raw = Some(raw); continue; } // nothing to morph to
                    if s.view.is_some() { // SETS: knob n picks cell n and morphs towards set n
                        if let Some(v) = s.view.as_mut() { if v.sel != k { cells_dirty[v.sel] = true; v.sel = k; v.armed = false; } }
                        let same = s.morph.as_ref().is_some_and(|m| m.target == k && m.glide.is_none());
                        if !same {
                            s.morph = programs::load(&progs, &s.def, k).filter(|p| p.def == s.def)
                                .map(|p| Morph { target: k, from: s.carry(), to: p, amount: 0.0, start: Some(pos), glide: None });
                        } else if let Some(mut m) = s.morph.take() {
                            let p0 = m.start.unwrap_or(pos);
                            m.amount = ((pos - p0).abs() / p0.max(1.0 - p0).max(0.05)).clamp(0.0, 1.0);
                            { let v = morph_values(&m, &toggles(&s)); apply_values(&mut s, &v, node, &send); }
                            if m.amount >= 0.999 && s.program != Some(k) { s.program = Some(k); let _ = programs::set_last(&progs, &s.def, k); }
                            s.morph = Some(m);
                        }
                        s.knobs[k].raw = Some(raw);
                        cells_dirty[k] = true; header_dirty = true;
                        continue;
                    }
                    let prev_pos = kn.raw.map(|r| r as f32 / 16383.0);
                    let mut changed = None;
                    if let Some(Some(p)) = s.params.get_mut(slot) {
                        if s.fine {
                            // FINE: the knob moves the value by a tenth of its own movement
                            if let Some(pp) = prev_pos { p.value = (p.value + (pos - pp) * FINE).clamp(0.0, 1.0); p.dirty = true; changed = Some(p.name.clone()); }
                        } else {
                            if !kn.picked {
                                let crossed = kn.raw.map_or(false, |r| (r as f32 / 16383.0 - p.value).signum() != (pos - p.value).signum());
                                if crossed || (pos - p.value).abs() <= PICKUP_TOL { kn.picked = true; println!("knob {:2} picked up {}", k + 1, p.name); }
                            }
                            if kn.picked { p.value = pos; p.dirty = true; changed = Some(p.name.clone()); }
                        }
                    }
                    kn.raw = Some(raw);
                    s.knobs[k] = kn;
                    cells_dirty[k] = true;
                    if changed.is_some() {
                        param_changed(&s, slot, spawn, node, &send, &outs, &mut clock_running, &mut sys_dirty, &mut header_dirty, &mut cells_dirty);
                    }
                }
                midi::Ev::Button(cc, down) => {
                    let n = cc as usize + 1;
                    let Some(b) = s.buttons.iter_mut().find(|b| b.map.n == n) else { continue };
                    let send_val = match (b.map.mode, down) {
                        (Mode::Toggle, true) => { b.on = !b.on; Some(b.on) }
                        (Mode::Toggle, false) => None,
                        (Mode::Hold, d) => { if b.on == d { None } else { b.on = d; Some(d) } }
                        (Mode::Trig, d) => { b.on = d; if d { Some(true) } else { None } }
                    };
                    if let Some(v) = send_val {
                        send(osc::msg("/n_set", &[Arg::I(node), Arg::S(&b.map.name), Arg::F(v as i32 as f32)]));
                        println!("button {n} {} = {}", b.map.name, v as i32);
                    }
                    header_dirty = true;
                }
            }
        }
        let now = Instant::now();
        if node != last_node { last_node = node; last_spawn = now; } // a patch swap just started a new node
        if spawn && now.duration_since(last_query) >= Duration::from_secs(1) {
            last_query = now;
            send(osc::msg("/n_query", &[Arg::I(node)]));
        }
        // clock out: stop when the synth stops playing
        if clock_running && (!s.play_on() || last_clk.map_or(true, |t| now.duration_since(t) > Duration::from_secs(1))) {
            outs.lock().unwrap().send(&[midiio::STOP]); clock_running = false;
        }
        // note offs
        if !note_offs.is_empty() {
            let mut o = outs.lock().unwrap();
            note_offs.retain(|&(t, ch, note)| if t <= now { o.send(&midiio::note_off(ch, note)); false } else { true });
        }
        // glide between programs
        if let Some(mut m) = s.morph.take() {
            if let (Some((t0, secs)), true) = (m.glide, now.duration_since(last_glide) >= Duration::from_millis(20)) {
                last_glide = now;
                m.amount = (now.duration_since(t0).as_secs_f32() / secs.max(0.01)).min(1.0);
                { let v = morph_values(&m, &toggles(&s)); apply_values(&mut s, &v, node, &send); }
                if m.amount >= 1.0 {
                    s.program = Some(m.target);
                    let _ = programs::set_last(&progs, &s.def, m.target);
                    println!("glide done: set {:02}", m.target + 1);
                    cells_dirty = [true; 16]; // once, for the LOADED marks
                }
                else { s.morph = Some(m); }
                header_dirty = true;
                // redraw only what moved: the target set's cell, or cells whose value changed
                if s.view.is_some() { if let Some(m) = &s.morph { cells_dirty[m.target] = true; } }
                else { for (k, d) in cells_dirty.iter_mut().enumerate() { if s.params.get(s.page * 16 + k).is_some_and(|p| p.as_ref().is_some_and(|p| p.dirty)) { *d = true; } } }
            } else { s.morph = Some(m); }
        }
        // modulators -> offsets per param
        let dt = now.duration_since(last_mod).as_secs_f32().min(0.1);
        last_mod = now;
        let mut offs = vec![0.0f32; s.params.len()];
        for (i, m) in modu.iter_mut().enumerate() {
            let n = i + 1;
            let depth = s.get(&format!("mod{n}_depth")) * 2.0 - 1.0;
            let out = m.tick(s.choice(&format!("mod{n}_shape"), mods::SHAPES.len()), Hint::exp(s.get(&format!("mod{n}_rate")), 0.01, 5.0), dt);
            if depth.abs() < 0.005 { continue; }
            if let Some(d) = s.dest(s.get(&format!("mod{n}_dest"))) { offs[d] += depth * 0.5 * out; }
        }
        let modulated: Vec<usize> = offs.iter().enumerate().filter(|(_, o)| **o != 0.0).map(|(i, _)| i).collect();
        let had: Vec<usize> = s.offs.iter().enumerate().filter(|(_, o)| **o != 0.0).map(|(i, _)| i).collect();
        s.offs = offs;
        // send changed values (knob value + modulation)
        for (i, p) in s.params.iter_mut().enumerate() {
            let Some(p) = p.as_mut() else { continue };
            if let (Some(i), Hint::Real(lo, hi, step)) = (p.score, &p.hint) {
                if p.dirty && now.duration_since(p.last_sent) >= SCORE_SEND_INTERVAL {
                    let t = Hint::real_text(p.value, *lo, *hi, *step);
                    if t != Hint::real_text(p.sent, *lo, *hi, *step) {
                        let _ = sock.send_to(&osc::msg("/picoterm/slider", &[Arg::I(s.score), Arg::I(i as i32), Arg::S(&t)]), ("127.0.0.1", PICOTERM_PORT));
                        p.last_sent = now;
                    }
                    p.dirty = false; p.sent = p.value;
                }
                continue;
            }
            if p.local { p.dirty = false; continue; }
            let v = (p.value + s.offs[i]).clamp(0.0, 1.0);
            if (p.dirty || (v - p.sent).abs() > 0.0005) && now.duration_since(p.last_sent) >= SEND_INTERVAL {
                pending.push((i, v));
                p.dirty = false; p.last_sent = now; p.sent = v;
                if verbose { println!("{} = {:.4}", p.name, v); }
            }
        }
        // one /n_set per up to 40 values: a set change or glide is a few messages,
        // not ~180 separate ones (that flood caused dropouts)
        for chunk in pending.chunks(40) {
            let mut a = vec![Arg::I(node)];
            for &(i, v) in chunk { if let Some(p) = s.params[i].as_ref() { a.push(Arg::S(&p.name)); a.push(Arg::F(v)); } }
            send(osc::msg("/n_set", &a));
        }
        pending.clear();
        if let Some(t) = sys_dirty { if now.duration_since(t) > Duration::from_secs(2) { save_system(&s, &progs); sys_dirty = None; } }
        if spawn && now.duration_since(last_watch) >= WATCH_INTERVAL {
            last_watch = now;
            let key = watch_key(&synthdefs, &s.def);
            // the source of the patch to play (the playing one, or one named in PATCH_FILE)
            // is new or changed: compile it; the reload below then swaps it in
            let want = key.0.clone();
            let src = (mtime(&s.builds.dirs.scd(&want)), mtime(&s.builds.dirs.sources.join(format!("{want}.map"))), want.clone());
            if src != src_seen && s.builds.compiling.is_none() {
                src_seen = src;
                let st = compile::status(&s.builds.dirs, &want);
                if (st == compile::Status::Changed || st == compile::Status::New) && s.builds.failure(&want).is_none() && s.builds.start(&want, &tx) { header_dirty = true; }
            }
            if key != watched && key.1.is_some() && s.builds.compiling.as_deref() != Some(key.0.as_str()) {
                watched = key.clone();
                let carry = s.carry();
                let before = s.def.clone();
                match swap(&mut s, &synthdefs, &key.0, &carry, &mut node, &send, now) {
                    Err(e) => eprintln!("reload: {e}"),
                    Ok(()) => { if s.def != before { s.program = None; } if let Some(v) = s.view.as_mut() { if let Some(l) = v.list.as_mut() { l.redraw(); } } header_dirty = true; cells_dirty = [true; 16]; }
                }
            }
        }
        if now.duration_since(last_sliders) >= Duration::from_millis(100) {
            last_sliders = now;
            let text = std::fs::read_to_string(SLIDERS).unwrap_or_default();
            if text != sliders_text {
                let new = parse_sliders(&text, now);
                if new.is_some() || text.is_empty() || text.ends_with("end\n") {
                    println!("score sliders: {}", new.as_ref().map_or(0, |(_, v)| v.iter().flatten().count()));
                    s.set_score(new);
                    sliders_text = text;
                    if s.view.is_none() { cells_dirty = [true; 16]; }
                    header_dirty = true;
                }
            }
            // opened on the calc: from one mixer to the other, if one of them plays. With
            // mini tracks playing along their mixer stays
            let open = std::fs::read_to_string(PIECE_OPEN).unwrap_or_default();
            let (want, minis) = (mixer_for(&open), Path::new(MINIS).exists());
            if spawn && s.view.is_none() && !open.trim().is_empty() && s.def != want && (s.def == PIECE_PATCH || s.def == SCORE_PATCH)
                && !(want == SCORE_PATCH && minis) && mixer_failed != open && s.builds.compiling.is_none() {
                if compile::status(&s.builds.dirs, want) != compile::Status::New && load_patch(&mut s, want, &progs, &synthdefs, &mut node, &send, spawn, Instant::now()) {
                    watched = watch_key(&synthdefs, &s.def); save_system(&s, &progs);
                    header_dirty = true; cells_dirty = [true; 16];
                } else { mixer_failed = open.clone(); } // not installed: don't try again for this one
            }
            // the song and the scenes of the open score
            let new = if want == SCORE_PATCH { Parts::parse(&std::fs::read_to_string(PARTS).unwrap_or_default()) } else { None };
            if new != s.parts {
                let was = s.parts_shown();
                let old = std::mem::replace(&mut s.parts, new);
                if let Some(k) = s.part_next { if s.parts.as_ref().is_none_or(|p| p.playing(k)) { s.part_next = None; cells_dirty[k] = true; } }
                if s.parts_shown() || was {
                    let same = match (&old, &s.parts) { (Some(a), Some(b)) => a.parts == b.parts && a.scenes == b.scenes && a.first() == b.first(), _ => false };
                    for k in 0..16 { // only what changed
                        if !same || [&old, &s.parts].iter().any(|p| p.as_ref().is_some_and(|p| p.playing(k))) { cells_dirty[k] = true; }
                    }
                    if !same { header_dirty = true; }
                }
            }
            // the score's own settings, for its mixer
            if s.def == SCORE_PATCH {
                let text = std::fs::read_to_string(MIX).unwrap_or_default();
                if text != mix_text || node != mix_node {
                    if let Some((serial, list)) = parse_mix(&text) {
                        if node != mix_node && serial != score_mix.serial { score_mix.set.clear(); }
                        let before: Vec<Option<f32>> = (0..16).map(|k| s.param(k).map(|p| p.value)).collect();
                        s.morph = None;
                        score_mix.apply(&mut s, serial, &list);
                        if s.view.is_none() { for k in 0..16 { if s.param(k).map(|p| p.value) != before[k] { cells_dirty[k] = true; } } }
                        mix_text = text;
                    }
                    mix_node = node;
                }
            } else { mix_text.clear(); score_mix = ScoreMix::default(); }
            // bc_picoterm's pages only shape mini tracks: skip them while a score is open alone
            let only = s.def == PIECE_PATCH && !minis && want == SCORE_PATCH;
            if only != s.only_score { s.only_score = only; header_dirty = true; println!("mixer pages {}", if only { "hidden" } else { "shown" }); }
            if s.leave_hidden() { header_dirty = true; if s.view.is_none() { cells_dirty = [true; 16]; } }
        }
        if let Some(f) = fbuf.as_mut() {
            if now.duration_since(last_draw) >= DRAW_INTERVAL {
                if s.view.is_none() { // modulated cells move
                    for i in modulated.iter().chain(&had) { if i / 16 == s.page { cells_dirty[i % 16] = true; } }
                }
                if s.rec.is_some() && now.duration_since(last_status) >= Duration::from_secs(1) { header_dirty = true; last_status = now; }
                if s.vol_shown.is_some_and(|t| now.duration_since(t) >= Duration::from_secs(2)) { s.vol_shown = None; header_dirty = true; }
                if s.view.as_ref().is_some_and(|v| v.patches) { // the PATCHES list, then its panel once the selection rests
                    cells_dirty = [false; 16];
                    if header_dirty { draw_header(f, &s, now); header_dirty = false; }
                    // rows and the panel never in the same frame: their dirty rectangles
                    // would merge into one full-screen write (see fb.rs)
                    let mut drew = false;
                    if let Some(l) = s.view.as_mut().and_then(|v| v.list.as_mut()) { drew = l.needs_rows(); l.draw_rows(f, 0, HEADER_H, browser::LIST_W, 4); }
                    if let Some(v) = s.view.as_ref() {
                        if !drew && v.list.as_ref().is_some_and(|l| l.panel_dirty) && now.duration_since(v.moved) >= PANEL_DELAY {
                            draw_patch_panel(f, v, &progs, &synthdefs, &s.builds);
                            // a piece panel covers the key hints: the next panel draws in full
                            if let Some(v) = s.view.as_mut() {
                                v.panel_drawn = !v.list.as_ref().and_then(|l| v.names.get(l.sel)).is_some_and(|d| d.starts_with("piece:"));
                                if let Some(l) = v.list.as_mut() { l.panel_dirty = false; }
                            }
                        }
                    }
                    f.flush();
                } else if header_dirty || cells_dirty.contains(&true) {
                    if header_dirty { draw_header(f, &s, now); header_dirty = false; }
                    // at most 4 cells a frame: a page change is drawn over ~130 ms
                    // instead of one 3 MB burst (see fb.rs)
                    let next: Vec<usize> = (0..16).filter(|&k| cells_dirty[k]).take(4).collect();
                    for k in next {
                        match &s.view { Some(v) => draw_prog_cell(f, &s, v, k), None => draw_cell(f, &s, k) }
                        cells_dirty[k] = false;
                    }
                    f.flush();
                }
                last_draw = now;
            }
        }
    }
}

#[cfg(test)]
mod pad_tests {
    use super::*;
    fn state() -> State {
        let k = |name: &str, default: f32, hint: Hint| Some(synthdef::KnobMap { name: name.into(), default, hint });
        let layout = vec![k("cutoff", 0.5, Hint::Value), k("wave", 0.0, Hint::Enum(vec!["SIN".into(), "TRI".into(), "SAW".into()])), k("len", 0.0, Hint::Int(1, 16))];
        let params = build_params(layout, &[], Instant::now());
        let d = std::env::temp_dir();
        State {
            def: "t".into(), offs: vec![0.0; params.len()], pages: params.len().div_ceil(16), params, knobs: [Knob::default(); 16], buttons: vec![], page: 0,
            midi: None, music: synthdef::Music::default(), titles: vec![], step: None, seq: None, view: None, program: None, morph: None,
            fine: false, rec: None, vol_shown: None, hw_vol: None, focus: None, score: 0, parts: None, part_next: None, only_score: false,
            builds: Builds { dirs: compile::Dirs::new(&d, &d), compiling: None, then_load: None, failed: HashMap::new() },
        }
    }
    fn label(s: &State, k: usize) -> String { s.label(s.param(k).unwrap()) }
    #[test] fn cursor_and_steps() {
        let mut s = state();
        assert_eq!(pad_edit(&mut s, input::DPAD_RIGHT, false), (vec![0], None)); // first press shows the cursor
        assert_eq!(pad_edit(&mut s, input::DPAD_RIGHT, false), (vec![0, 1], None));
        assert_eq!(pad_edit(&mut s, input::DPAD_UP, false).0, Vec::<usize>::new()); // top row: stays
        // a list moves one choice per press, landing mid-choice
        assert_eq!(label(&s, 1), "SIN");
        assert_eq!(pad_edit(&mut s, input::DPAD_RIGHT, true).1, Some(1));
        assert_eq!(label(&s, 1), "TRI");
        pad_edit(&mut s, input::DPAD_RIGHT, true);
        assert_eq!(label(&s, 1), "SAW");
        assert_eq!(pad_edit(&mut s, input::DPAD_RIGHT, true).1, None); // last choice: no change
        // whole numbers: one per press, up = 4
        pad_edit(&mut s, input::DPAD_RIGHT, false);
        assert_eq!(label(&s, 2), "1");
        pad_edit(&mut s, input::DPAD_RIGHT, true);
        assert_eq!(label(&s, 2), "2");
        pad_edit(&mut s, input::DPAD_UP, true);
        assert_eq!(label(&s, 2), "6");
        // continuous: 2%, up 10%, X (fine) 0.2%
        s.focus = Some(0);
        pad_edit(&mut s, input::DPAD_RIGHT, true);
        assert!((s.param(0).unwrap().value - 0.52).abs() < 1e-4);
        pad_edit(&mut s, input::DPAD_DOWN, true);
        assert!((s.param(0).unwrap().value - 0.42).abs() < 1e-4);
        s.fine = true;
        pad_edit(&mut s, input::DPAD_RIGHT, true);
        assert!((s.param(0).unwrap().value - 0.422).abs() < 1e-4);
        s.fine = false;
        // B + A: back to the default
        assert_eq!(pad_reset(&mut s).1, Some(0));
        assert_eq!(s.param(0).unwrap().value, 0.5);
    }
    #[test] fn parts() {
        let p = Parts::parse("2 40 B\npart A 16\npart B 8\npart C 32\nscene A 4\nscene B 6\nscene C 9\nend\n").unwrap();
        assert_eq!(p.cell(1), Some((2, "B", 8)));
        assert_eq!(p.cell(3), None);
        assert_eq!(p.cell(12), Some((0, "A", 4)));
        assert_eq!(p.cell(15), None); // no scene D
        assert!(p.playing(1) && p.playing(13) && !p.playing(0) && !p.playing(12));
        assert!(Parts::parse("2 40 B\npart A 16\n").is_none()); // half written
        let many: String = (0..20).map(|_| "part A 4\n").collect();
        let p = Parts::parse(&format!("14 0 A\n{many}end\n")).unwrap();
        assert_eq!((p.first(), p.cell(0).unwrap().0, p.cell(7).unwrap().0, p.cell(8)), (12, 13, 20, None));
    }
    #[test] fn store_for_a_scene() {
        let mut s = state();
        let mut m = ScoreMix::default();
        m.apply(&mut s, "1".into(), &[("cutoff".into(), ".2".into())]);
        s.params[0].as_mut().unwrap().value = 0.8; // by hand
        m.apply(&mut s, "1".into(), &[("cutoff".into(), ".3".into())]);
        assert_eq!(s.params[0].as_ref().unwrap().value, 0.8); // yours
        let t = m.store(&s);
        assert!(t.starts_with("cutoff 0.800 0\nwave SIN "), "{t}");
        m.apply(&mut s, "1".into(), &[("cutoff".into(), ".3".into())]);
        assert!((s.params[0].as_ref().unwrap().value - 0.3).abs() < 1e-4); // the score's again
    }
    #[test] fn score_mix() {
        let mut s = state();
        let get = |s: &State, n: &str| s.params.iter().flatten().find(|p| p.name == n).map(|p| s.label(p)).unwrap();
        let mut m = ScoreMix::default();
        let go = |s: &mut State, m: &mut ScoreMix, t: &str| { let (n, l) = parse_mix(t).unwrap(); m.apply(s, n, &l); };
        assert!(parse_mix("1\ncutoff .3\n").is_none()); // half written
        s.params[2].as_mut().unwrap().value = 1.0;
        go(&mut s, &mut m, "1\ncutoff .3\nwave tri\nmod1_dest cutoff\nmod1_rate 0.5\nmod1_depth -0.2\nnonsense 1\nend\n");
        assert_eq!((get(&s, "cutoff").as_str(), get(&s, "wave").as_str(), get(&s, "len").as_str()), ("0.300", "TRI", "1")); // len: its default
        assert_eq!((get(&s, "mod1_dest").as_str(), get(&s, "mod1_rate").as_str(), get(&s, "mod1_depth").as_str()), ("CUTOFF", "0.500", "-0.20"));
        // by hand: what the score doesn't change stays, what it moves on is left to the hand
        s.params[2].as_mut().unwrap().value = 0.5;
        go(&mut s, &mut m, "1\ncutoff .4\nwave saw\nend\n");
        assert_eq!((get(&s, "cutoff").as_str(), get(&s, "wave").as_str(), get(&s, "mod1_dest").as_str()), ("0.400", "SAW", "OFF"));
        assert_eq!(s.param(2).unwrap().value, 0.5);
        s.params[0].as_mut().unwrap().value = 0.9;
        go(&mut s, &mut m, "1\ncutoff .5\nwave saw\nend\n");
        go(&mut s, &mut m, "1\ncutoff .6\nwave saw\nend\n");
        assert_eq!(get(&s, "cutoff"), "0.900");
        go(&mut s, &mut m, "2\ncutoff .6\nend\n"); // started again
        assert_eq!((get(&s, "cutoff").as_str(), get(&s, "wave").as_str()), ("0.600", "SIN"));
        // a score without settings: those of the last one go, others stay
        s.params[1].as_mut().unwrap().value = 0.9;
        go(&mut s, &mut m, "3\nend\n");
        assert_eq!((get(&s, "cutoff").as_str(), get(&s, "wave").as_str()), ("0.500", "SAW"));
    }
    #[test] fn score_sliders() {
        let mut s = state();
        let now = Instant::now();
        assert!(parse_sliders("1\n0.8 0 1 0.001 bd gain\n", now).is_none()); // half written
        let two = "1\n0.8 0 1 0.001 bd gain\n800 100 4000 10 bass lpf\nend\n";
        let pages = s.pages;
        s.set_score(parse_sliders(two, now));
        assert_eq!((s.pages, s.page, s.score), (pages + 1, pages, 1)); // its page comes up
        assert_eq!(s.titles[pages].as_deref(), Some("SCORE"));
        assert_eq!((label(&s, 0).as_str(), label(&s, 1).as_str()), ("0.8", "800"));
        s.focus = Some(1);
        pad_edit(&mut s, input::DPAD_RIGHT, true);
        assert_eq!(label(&s, 1), "880"); // 2% of the range, on a step of 10
        s.fine = true;
        pad_edit(&mut s, input::DPAD_RIGHT, true);
        assert_eq!(label(&s, 1), "890");
        for _ in 0..20 { s.fine = false; pad_edit(&mut s, input::DPAD_UP, true); }
        assert_eq!(label(&s, 1), "4000");
        // never part of a set, or of what a patch swap carries over
        assert!(s.snapshot().values.iter().chain(&s.carry()).all(|(n, _)| !n.contains(' ')));
        // the same slider with the same value keeps its knob
        s.knobs[0].picked = true; s.knobs[1].picked = true;
        s.set_score(parse_sliders("2\n0.8 0 1 0.001 bd gain\n900 100 4000 10 bass lpf\nend\n", now));
        assert!(s.knobs[0].picked && !s.knobs[1].picked);
        s.set_score(None);
        assert_eq!((s.pages, s.page, s.titles.len()), (pages, 0, pages));
    }
    #[test] fn mixer_pages_hidden() {
        let mut s = state(); // one patch page, MOD, SYS
        assert_eq!(s.shown_pages(), (0..s.pages).collect::<Vec<_>>());
        let sys = s.pages - 1;
        assert!(s.params[sys * 16].as_ref().unwrap().name.starts_with("sys_"));
        s.only_score = true;
        assert!(s.leave_hidden()); // no sliders yet: SYS
        assert_eq!((s.page, s.shown_pages()), (sys, vec![sys]));
        s.turn_page(true);
        assert_eq!(s.page, sys);
        s.set_score(parse_sliders("1\n0.8 0 1 0.001 bd gain\nend\n", Instant::now()));
        assert_eq!((s.page, s.shown_pages()), (sys + 1, vec![sys, sys + 1])); // the score's page comes up
        s.turn_page(true);
        assert_eq!(s.page, sys);
        s.turn_page(false);
        assert_eq!(s.page, sys + 1);
        s.page = 0; // a patch loaded with the sliders already there
        assert!(s.leave_hidden());
        assert_eq!(s.page, sys + 1);
        s.set_score(None);
        s.leave_hidden();
        assert_eq!(s.page, sys);
        s.only_score = false;
        s.turn_page(true);
        assert_eq!(s.page, 0);
    }
    #[test] fn slider_text() {
        assert_eq!(Hint::real_text(1.0, 0.0, 1.0, 0.001), "1.0");
        assert_eq!(Hint::real_text(0.62, 0.0, 1.0, 0.001), "0.62");
        assert_eq!(Hint::real_text(0.5, -12.0, 12.0, 1.0), "0");
        assert_eq!(Hint::real_text(0.5, 0.0, 1.0, 0.1), "0.5");
        assert_eq!(Hint::real_text(0.0, 0.5, 4.5, 1.0), "0.5");
    }
}

//! bcknobs: 16 absolute 14-bit MIDI knobs -> OSC /n_set on one scsynth synth,
//! with an optional 4x4 parameter grid on the Brick's screen (--display).
//! The controller's 4 buttons drive patch controls set in `<def>.map`
//! (`b1=play b2=freeze b3=t_mutate:trig b4=fill:hold`; default b1=play,
//! b2=freeze). Brick buttons: A/B = controller buttons 1/2, L1/R1 = page,
//! SELECT+START = quit. std only.
//!
//! The knob layout comes from the SynthDef itself (control names + defaults),
//! or from `<def>.map` next to it. 16 knobs per page. Pickup (soft takeover):
//! after start or a page change a knob only takes over once it crosses the
//! parameter's current value, so nothing jumps.
//!
//! Hot reload (with --spawn): the patch name lives in /tmp/brickcollider/patch.
//! When that file, `<patch>.scsyndef` or `<patch>.map` changes, bcknobs loads the
//! def into scsynth and swaps the running synth in one bundle (new node after the
//! old one, old one freed), carrying over values of controls with the same name.
//! scripts/push-synth.sh does the Mac side. No audio or UI restart.
//!
//! Programs: SELECT opens the PROGRAMS page, 16 stored snapshots (patch + values)
//! in <bundle>/programs/NN.prog. Move a knob to pick a cell, A loads it, START stores
//! the current sound there (press START twice), L1/R1 load the previous/next stored
//! program, B or SELECT goes back. A program of another patch switches the patch.
//!
//! Usage: bcknobs [--def bc_perf] [--spawn] [--display] [--node 3000]
//!                [--port 57110] [--dev /dev/snd/midiC1D0] [--synthdefs DIR]
mod fb;
mod font;
mod input;
mod midi;
mod osc;
mod programs;
mod synthdef;

use osc::Arg;
use std::fs::File;
use std::io::Read;
use std::net::UdpSocket;
use std::path::PathBuf;
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// Physical knob (1..16, rows of 4 from the top left) -> CC number (MSB). On the
/// OpenDeck pico_pe the CC counts down: knob 1 = CC 15 ... knob 16 = CC 0.
const KNOB_CC: [u8; 16] = [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0];

const DEADBAND: u16 = 6; // of 16383
const PICKUP_TOL: f32 = 0.02;
const SEND_INTERVAL: Duration = Duration::from_millis(10); // <=100 msgs/s per knob
const DRAW_INTERVAL: Duration = Duration::from_millis(33); // <=30 fps
const WATCH_INTERVAL: Duration = Duration::from_millis(300);
const PATCH_FILE: &str = "/tmp/brickcollider/patch";

fn mtime(p: &std::path::Path) -> Option<std::time::SystemTime> { std::fs::metadata(p).ok()?.modified().ok() }

/// What a reload depends on: patch name and the mtimes of its def and map.
fn watch_key(dir: &std::path::Path, fallback: &str) -> (String, Option<std::time::SystemTime>, Option<std::time::SystemTime>) {
    let name = std::fs::read_to_string(PATCH_FILE).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| fallback.to_string());
    let (d, m) = (mtime(&dir.join(format!("{name}.scsyndef"))), mtime(&dir.join(format!("{name}.map"))));
    (name, d, m)
}

/// New params from a layout, taking the value of any control named in `carry`.
fn build_params(layout: Vec<Option<synthdef::KnobMap>>, carry: &[(String, f32)], now: Instant) -> Vec<Option<Param>> {
    layout.into_iter().map(|p| p.map(|k| {
        let value = carry.iter().find(|(n, _)| *n == k.name).map_or(k.default, |(_, v)| *v);
        Param { name: k.name, value, hint: k.hint, dirty: false, last_sent: now }
    })).collect()
}

/// Which marker a synth reply moves: `/step` frames the n-th `:step` knob (palette
/// slot), `/seq` the n-th `:slot` knob (sequence step).
#[derive(Clone, Copy, PartialEq)]
enum Mark { Step, Seq }

enum Ev { Bytes(Vec<u8>), Midi(Option<String>), Pad(u16, i32), Mark(Mark, usize) }

/// The PROGRAMS page: selected cell, START pressed once (store armed), stored defs.
struct ProgView { sel: usize, armed: bool, list: Vec<Option<String>> }

struct Param { name: String, value: f32, hint: synthdef::Hint, dirty: bool, last_sent: Instant }

#[derive(Clone, Copy, Default)]
struct Knob { raw: Option<u16>, picked: bool }

struct Btn { map: synthdef::ButtonMap, on: bool }

struct State {
    def: String,
    params: Vec<Option<Param>>, // page-major, 16 per page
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
    program: Option<usize>, // last loaded or stored program
}

/// Buttons for a (re)loaded layout. Toggles keep their state by name; "play"
/// starts on when bcknobs spawns the synth; others start at the def's default.
fn build_buttons(maps: Vec<synthdef::ButtonMap>, old: &[Btn], spawn: bool) -> Vec<Btn> {
    maps.into_iter().map(|m| {
        let on = match m.mode {
            synthdef::Mode::Toggle => old.iter().find(|b| b.map.name == m.name).map_or(m.default > 0.5 || (spawn && m.name == "play"), |b| b.on),
            _ => false,
        };
        Btn { map: m, on }
    }).collect()
}

impl State {
    /// Grid slot of the i-th knob with this hint (`:step` = palette, `:slot` = sequence).
    fn nth_slot(&self, hint: &synthdef::Hint, i: usize) -> Option<usize> {
        self.params.iter().enumerate().filter(|(_, p)| p.as_ref().is_some_and(|p| p.hint == *hint)).nth(i).map(|(slot, _)| slot)
    }
    fn mark_slot(&self, m: Mark, i: usize) -> Option<usize> {
        self.nth_slot(&if m == Mark::Step { synthdef::Hint::Step } else { synthdef::Hint::Slot }, i)
    }
    fn step_label(&self, v: f32) -> String {
        let scale = self.params.iter().flatten().find(|p| p.hint == synthdef::Hint::Scale).map_or(0.0, |p| p.value);
        self.music.step_label(v, scale)
    }
    fn label(&self, p: &Param) -> String {
        use synthdef::Hint;
        match &p.hint {
            Hint::Value => format!("{:.3}", p.value),
            Hint::Scale => self.music.scale_name(p.value).to_string(),
            Hint::Step => self.step_label(p.value),
            Hint::Slot => {
                let palette = self.params.iter().flatten().filter(|q| q.hint == Hint::Step).count().max(1);
                match self.music.slot_index(p.value, palette) {
                    None if p.value < self.music.rest => "REST".into(),
                    None => "TIE".into(),
                    Some(i) => {
                        let note = self.nth_slot(&Hint::Step, i).and_then(|k| self.params[k].as_ref()).map(|q| self.step_label(q.value));
                        match note { Some(n) => format!("{}:{n}", i + 1), None => format!("{}", i + 1) }
                    }
                }
            }
            Hint::Enum(names) => names.get(Hint::choice(p.value, names.len())).cloned().unwrap_or_default(),
            Hint::Int(lo, hi) => format!("{}", lo + (p.value.clamp(0.0, 1.0) * (hi - lo) as f32).round() as i32),
        }
    }
    /// The current sound as a program: knob values and toggle/hold buttons except play.
    fn snapshot(&self) -> programs::Program {
        let mut values: Vec<(String, f32)> = self.params.iter().flatten().map(|p| (p.name.clone(), p.value)).collect();
        for b in self.buttons.iter().filter(|b| b.map.mode == synthdef::Mode::Toggle && b.map.name != "play") {
            values.push((b.map.name.clone(), b.on as i32 as f32));
        }
        programs::Program { def: self.def.clone(), values }
    }
    fn carry(&self) -> Vec<(String, f32)> { self.params.iter().flatten().map(|p| (p.name.clone(), p.value)).collect() }
    fn slot(&self, k: usize) -> usize { self.page * 16 + k }
    fn param(&self, k: usize) -> Option<&Param> { self.params.get(self.slot(k)).and_then(|p| p.as_ref()) }
}

fn button_names(s: &State) -> String {
    s.buttons.iter().map(|b| format!("b{}={}:{:?}", b.map.n, b.map.name, b.map.mode).to_lowercase()).collect::<Vec<_>>().join(" ")
}

/// /s_new args setting every knob and toggle/hold control to its current value.
fn synth_args<'a>(s: &'a State, def: &'a str, node: i32, action: i32, target: i32) -> Vec<Arg<'a>> {
    let mut a = vec![Arg::S(def), Arg::I(node), Arg::I(action), Arg::I(target)];
    for p in s.params.iter().flatten() { a.push(Arg::S(&p.name)); a.push(Arg::F(p.value)); }
    for b in s.buttons.iter().filter(|b| b.map.mode != synthdef::Mode::Trig) { a.push(Arg::S(&b.map.name)); a.push(Arg::F(b.on as i32 as f32)); }
    a
}

fn find_midi_dev() -> Option<String> {
    let mut devs: Vec<String> = std::fs::read_dir("/dev/snd").ok()?
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|n| n.starts_with("midiC") && n.ends_with("D0"))
        .map(|n| format!("/dev/snd/{n}")).collect();
    devs.sort();
    devs.into_iter().next()
}

/// Reader thread: (re)opens the MIDI device whenever it appears; survives unplugging.
fn midi_thread(fixed: Option<String>, tx: mpsc::Sender<Ev>) {
    loop {
        let Some(dev) = fixed.clone().or_else(find_midi_dev) else { std::thread::sleep(Duration::from_secs(1)); continue };
        let Ok(mut f) = File::open(&dev) else { std::thread::sleep(Duration::from_secs(1)); continue };
        if tx.send(Ev::Midi(Some(dev))).is_err() { return; }
        let mut buf = [0u8; 256];
        loop {
            let n = match f.read(&mut buf) { Ok(0) | Err(_) => break, Ok(n) => n };
            if tx.send(Ev::Bytes(buf[..n].to_vec())).is_err() { return; }
        }
        if tx.send(Ev::Midi(None)).is_err() { return; }
        std::thread::sleep(Duration::from_secs(1));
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
const HEADER_H: usize = 48;
const PLAYING: u32 = 0xFF3CD070;

fn draw_header(fb: &mut fb::Fb, s: &State) {
    fb.rect(0, 0, fb.w, HEADER_H, BG);
    if let Some(v) = &s.view {
        fb.text(16, 14, 3, GREEN, "PROGRAMS");
        if v.armed { fb.text(210, 18, 2, RED, &format!("START AGAIN: STORE {} TO {:02}   B: CANCEL", s.def.to_uppercase(), v.sel + 1)); }
        else { fb.text(210, 18, 2, NAME, "KNOB PICK  A LOAD  START STORE  L1/R1 PREV/NEXT  B BACK"); }
        return;
    }
    // page name from the map's @page, else the patch name
    let title = s.titles.get(s.page).cloned().flatten().unwrap_or_else(|| s.def.clone()).to_uppercase();
    let name: String = title.chars().take(if s.pages > 1 { 7 } else { 9 }).collect();
    let w = fb.text(16, 14, 3, NAME, &name);
    if s.pages > 1 { fb.text(16 + w + 6, 18, 2, DIM, &format!("{}/{}", s.page + 1, s.pages)); }
    for b in &s.buttons {
        let label: String = b.map.name.trim_start_matches("t_").chars().take(7).collect();
        let col = if !b.on { DIM } else if b.map.name == "play" { GREEN } else { CYAN };
        fb.text(210 + (b.map.n - 1) * 168, 14, 3, col, &format!("{} {label}", b.map.n));
    }
    match &s.midi { Some(_) => fb.text(1024 - 16 - 4 * 18, 14, 3, GREEN, "MIDI"), None => fb.text(1024 - 16 - 7 * 18, 14, 3, RED, "NO MIDI") };
}

fn draw_cell(fb: &mut fb::Fb, s: &State, k: usize) {
    let (cw, ch) = (fb.w / 4, (fb.h - HEADER_H) / 4);
    let (x, y) = ((k % 4) * cw, HEADER_H + (k / 4) * ch);
    fb.rect(x, y, cw, ch, BG);
    let (ix, iy, iw, ih) = (x + 4, y + 4, cw - 8, ch - 8);
    let Some(p) = s.param(k) else {
        fb.rect(ix, iy, iw, ih, CELL_EMPTY);
        fb.text(ix + 12, iy + 12, 3, DIM, &format!("{}", k + 1));
        return;
    };
    let kn = s.knobs[k];
    let slot = Some(s.slot(k));
    let playing = s.step.and_then(|i| s.mark_slot(Mark::Step, i)) == slot || s.seq.and_then(|i| s.mark_slot(Mark::Seq, i)) == slot;
    if playing { fb.rect(ix - 4, iy - 4, iw + 8, ih + 8, PLAYING); } // playing slot / step: green frame
    fb.rect(ix, iy, iw, ih, CELL);
    let name: String = p.name.chars().take((iw - 24) / 18).collect();
    fb.text(ix + 12, iy + 12, 3, NAME, &name);
    let label = s.label(p);
    let scale = match label.chars().count() { 0..=6 => 6, 7 => 5, _ => 4 };
    let label: String = label.chars().take((iw - 24) / (6 * scale)).collect();
    fb.text(ix + 12, iy + 52, scale, VALUE, &label);
    let (bx, by, bw, bh) = (ix + 12, iy + ih - 40, iw - 24, 24);
    fb.rect(bx, by, bw, bh, BAR_BG);
    fb.rect(bx, by, (p.value.clamp(0.0, 1.0) * bw as f32) as usize, bh, if kn.picked { BAR } else { BAR_WAIT });
    if let (false, Some(raw)) = (kn.picked, kn.raw) {
        // where the knob physically is, until it picks the value up
        let mx = bx + ((raw as f32 / 16383.0) * (bw - 4) as f32) as usize;
        fb.rect(mx, by - 6, 4, bh + 12, VALUE);
    }
}

fn draw_prog_cell(fb: &mut fb::Fb, s: &State, v: &ProgView, k: usize) {
    let (cw, ch) = (fb.w / 4, (fb.h - HEADER_H) / 4);
    let (x, y) = ((k % 4) * cw, HEADER_H + (k / 4) * ch);
    fb.rect(x, y, cw, ch, BG);
    let (ix, iy, iw, ih) = (x + 4, y + 4, cw - 8, ch - 8);
    let loaded = s.program == Some(k);
    let frame = if v.sel == k { Some(if v.armed { RED } else { CYAN }) } else if loaded { Some(GREEN) } else { None };
    if let Some(c) = frame { fb.rect(ix - 4, iy - 4, iw + 8, ih + 8, c); }
    let def = v.list.get(k).cloned().flatten();
    fb.rect(ix, iy, iw, ih, if def.is_some() { CELL } else { CELL_EMPTY });
    fb.text(ix + 12, iy + 12, 3, NAME, &format!("{:02}", k + 1));
    match def {
        Some(d) => { let d: String = d.to_uppercase().chars().take(9).collect(); fb.text(ix + 12, iy + 60, 4, VALUE, &d); }
        None => { fb.text(ix + 12, iy + 60, 3, DIM, "EMPTY"); }
    }
    if loaded { fb.text(ix + 12, iy + ih - 40, 3, GREEN, "LOADED"); }
}

/// Load a patch and swap the running synth to it (new node after the old, old freed,
/// in one bundle as the /d_load completion). Values come from `carry` by name.
fn swap(s: &mut State, dir: &std::path::Path, name: &str, carry: &[(String, f32)], node: &mut i32, send: &dyn Fn(Vec<u8>), now: Instant) -> Result<(), String> {
    let (sd, layout) = synthdef::load(dir, name)?;
    let old_names: Vec<Option<String>> = s.params.iter().map(|p| p.as_ref().map(|p| p.name.clone())).collect();
    s.params = build_params(layout.knobs, carry, now);
    s.music = layout.music; s.titles = layout.titles; s.step = None; s.seq = None;
    s.buttons = build_buttons(layout.buttons, &s.buttons, true);
    for b in s.buttons.iter_mut().filter(|b| b.map.mode == synthdef::Mode::Toggle && b.map.name != "play") {
        if let Some((_, v)) = carry.iter().find(|(n, _)| *n == b.map.name) { b.on = *v > 0.5; }
    }
    s.def = sd.name.clone();
    s.pages = s.params.len().div_ceil(16).max(1);
    s.page = s.page.min(s.pages - 1);
    for k in 0..16 { // a knob keeps control only if its slot shows the same control
        let slot = s.slot(k);
        let same = old_names.get(slot).cloned().flatten() == s.params.get(slot).and_then(|p| p.as_ref()).map(|p| p.name.clone());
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

/// Program n: same patch = set the values; another patch = switch to it (needs --spawn).
fn load_program(s: &mut State, n: usize, progs: &std::path::Path, dir: &std::path::Path, node: &mut i32, send: &dyn Fn(Vec<u8>), spawn: bool, now: Instant) -> bool {
    let Some(p) = programs::load(progs, n) else { println!("program {:02}: empty", n + 1); return false };
    if p.def == s.def {
        for (k, v) in &p.values {
            if let Some(q) = s.params.iter_mut().flatten().find(|q| q.name == *k) { q.value = *v; q.dirty = true; }
            else if let Some(b) = s.buttons.iter_mut().find(|b| b.map.name == *k && b.map.mode == synthdef::Mode::Toggle) {
                b.on = *v > 0.5;
                send(osc::msg("/n_set", &[Arg::I(*node), Arg::S(&b.map.name), Arg::F(b.on as i32 as f32)]));
            }
        }
    } else if spawn {
        let _ = std::fs::write(PATCH_FILE, format!("{}\n", p.def));
        if let Err(e) = swap(s, dir, &p.def, &p.values, node, send, now) { eprintln!("program {:02}: {e}", n + 1); return false; }
    } else { eprintln!("program {:02} is {}: switching patches needs --spawn", n + 1, p.def); return false; }
    for kn in s.knobs.iter_mut() { kn.picked = false; }
    s.program = Some(n);
    println!("program {:02} loaded ({})", n + 1, p.def);
    true
}

fn main() {
    let mut def = "bc_perf".to_string(); let mut spawn = false; let mut display = false;
    let mut node = 3000i32; let mut port = 57110u16; let mut dev: Option<String> = None;
    let mut synthdefs: Option<PathBuf> = None; let mut progs: Option<PathBuf> = None;
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--def" => def = it.next().unwrap_or(def),
            "--spawn" => spawn = true,
            "--display" => display = true,
            "--node" => node = it.next().and_then(|v| v.parse().ok()).unwrap_or(node),
            "--port" => port = it.next().and_then(|v| v.parse().ok()).unwrap_or(port),
            "--dev" => dev = it.next(),
            "--synthdefs" => synthdefs = it.next().map(PathBuf::from),
            "--programs" => progs = it.next().map(PathBuf::from),
            _ => { eprintln!("usage: bcknobs [--def NAME] [--spawn] [--display] [--node N] [--port N] [--dev PATH] [--synthdefs DIR] [--programs DIR]"); std::process::exit(2); }
        }
    }
    // default: <bundle>/synthdefs, the binary living in <bundle>/bin
    let synthdefs = synthdefs.unwrap_or_else(|| {
        std::env::current_exe().ok().and_then(|e| Some(e.parent()?.parent()?.join("synthdefs"))).unwrap_or_else(|| "synthdefs".into())
    });
    let progs = progs.unwrap_or_else(|| synthdefs.parent().map_or("programs".into(), |b| b.join("programs")));
    let (sd, layout) = synthdef::load(&synthdefs, &def).unwrap_or_else(|e| { eprintln!("{e}"); std::process::exit(1) });
    let now = Instant::now();
    let pages = layout.knobs.len().div_ceil(16).max(1);
    let mut s = State {
        def: sd.name.clone(),
        params: build_params(layout.knobs, &[], now),
        knobs: [Knob::default(); 16], buttons: build_buttons(layout.buttons, &[], spawn), page: 0, pages,
        midi: None, music: layout.music, titles: layout.titles, step: None, seq: None, view: None, program: None,
    };
    let names: Vec<&str> = s.params.iter().map(|p| p.as_ref().map_or("-", |p| p.name.as_str())).collect();
    println!("bcknobs: {} -> udp 127.0.0.1:{port} node {node}; {} page(s): {}; buttons: {}", s.def, pages, names.join(" "), button_names(&s));

    let sock = UdpSocket::bind("127.0.0.1:0").expect("udp bind");
    let target = format!("127.0.0.1:{port}");
    let reply_sock = sock.try_clone().expect("udp clone");
    let send = |m: Vec<u8>| { let _ = sock.send_to(&m, &target); };
    if spawn {
        // scsynth on its own has only the root group 0: make the default group 1
        send(osc::msg("/g_new", &[Arg::I(1), Arg::I(0), Arg::I(0)]));
        send(osc::msg("/s_new", &synth_args(&s, &s.def, node, 0, 1)));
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
    { let tx = tx.clone(); std::thread::spawn(move || midi_thread(dev, tx)); }
    // replies from scsynth: /step or /seq <node> <id> <index> from SendReply (after /notify 1)
    send(osc::msg("/notify", &[Arg::I(1)]));
    { let tx = tx.clone(); std::thread::spawn(move || {
        let mut buf = [0u8; 1024];
        while let Ok(n) = reply_sock.recv(&mut buf) {
            for (addr, m) in [("/step", Mark::Step), ("/seq", Mark::Seq)] {
                if let Some(v) = osc::parse_last_float(&buf[..n], addr) { if tx.send(Ev::Mark(m, v.max(0.0) as usize)).is_err() { return; } }
            }
        }
    }); }

    let mut fbuf = None;
    if display {
        match fb::Fb::open() { Ok(f) => fbuf = Some(f), Err(e) => eprintln!("display: /dev/fb0: {e}") }
        match input::find("TRIMUI Player1").or_else(|| Some("/dev/input/event3".into())) {
            Some(path) => { let tx = tx.clone(); std::thread::spawn(move || {
                if let Err(e) = input::run(&path, |c, v| { let _ = tx.send(Ev::Pad(c, v)); }) { eprintln!("buttons: {path}: {e}"); }
            }); }
            None => {}
        }
    }
    drop(tx);

    let mut header_dirty = true; let mut cells_dirty = [true; 16];
    let mut last_draw = Instant::now() - DRAW_INTERVAL;
    let (mut select, mut start) = (false, false);
    let mut combo = false; // START went down while SELECT was held: SELECT's release isn't a tap
    let mut parser = midi::Midi14::new();
    let mut midi_ev: Vec<midi::Ev> = Vec::new();
    let mut last_bytes = Instant::now();
    let verbose = std::env::var_os("BCKNOBS_VERBOSE").is_some();

    loop {
        match rx.recv_timeout(SEND_INTERVAL) {
            Ok(Ev::Bytes(bytes)) => {
                for b in bytes { parser.feed(b, &mut midi_ev); }
                last_bytes = Instant::now();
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
                match code {
                    input::BTN_SELECT if value != 2 => { if down { combo = false } else if !combo { tap_select = true } select = down; }
                    input::BTN_START => { start = down; if down && select { combo = true } }
                    _ => {}
                }
                if select && start {
                    println!("quit (SELECT+START)");
                    send(osc::msg("/n_free", &[Arg::I(node)]));
                    if let Some(f) = fbuf.as_mut() { f.rect(0, 0, f.w, f.h, 0xFF000000); f.flush(); }
                    std::process::exit(0);
                }
                if value == 2 { continue; } // autorepeat
                if tap_select { // SELECT: open / close the PROGRAMS page
                    s.view = match s.view { Some(_) => None, None => Some(ProgView { sel: s.program.unwrap_or(0), armed: false, list: programs::list(&progs) }) };
                    for kn in s.knobs.iter_mut() { kn.picked = false; }
                    header_dirty = true; cells_dirty = [true; 16];
                    continue;
                }
                if let Some(sel) = s.view.as_ref().map(|v| v.sel) {
                    let mut target = None;
                    match code {
                        input::BTN_A if down => target = Some(sel),
                        input::BTN_B if down => s.view = None,
                        input::BTN_START if down && !select => {
                            let armed = s.view.as_ref().is_some_and(|v| v.armed);
                            if armed {
                                match programs::save(&progs, sel, &s.snapshot()) {
                                    Ok(()) => { println!("program {:02} stored ({})", sel + 1, s.def); s.program = Some(sel); }
                                    Err(e) => eprintln!("program {:02}: {e}", sel + 1),
                                }
                                if let Some(v) = s.view.as_mut() { v.armed = false; v.list = programs::list(&progs); }
                            } else if let Some(v) = s.view.as_mut() { v.armed = true; }
                        }
                        input::BTN_L1 | input::BTN_R1 if down => {
                            let list = s.view.as_ref().map(|v| v.list.clone()).unwrap_or_default();
                            let from = s.program.unwrap_or(sel);
                            let n = programs::COUNT;
                            target = (1..=n).map(|d| if code == input::BTN_R1 { (from + d) % n } else { (from + n - d) % n })
                                .find(|&i| list.get(i).is_some_and(|d| d.is_some()));
                        }
                        _ => {}
                    }
                    if let Some(t) = target {
                        if load_program(&mut s, t, &progs, &synthdefs, &mut node, &send, spawn, Instant::now()) { watched = watch_key(&synthdefs, &s.def); }
                        if let Some(v) = s.view.as_mut() { v.sel = t; v.armed = false; }
                    }
                    if s.view.is_none() { for kn in s.knobs.iter_mut() { kn.picked = false; } }
                    header_dirty = true; cells_dirty = [true; 16];
                    continue;
                }
                match code {
                    input::BTN_A => midi_ev.push(midi::Ev::Button(0, down)), // = controller button 1
                    input::BTN_B => midi_ev.push(midi::Ev::Button(1, down)), // = controller button 2
                    input::BTN_L1 | input::BTN_R1 if down && s.pages > 1 => {
                        s.page = if code == input::BTN_R1 { (s.page + 1) % s.pages } else { (s.page + s.pages - 1) % s.pages };
                        for kn in s.knobs.iter_mut() { kn.picked = false; } // keep raw: crossing still detectable
                        header_dirty = true; cells_dirty = [true; 16];
                    }
                    _ => {}
                }
                if verbose { println!("pad {code} {value}"); }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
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
                    if let Some(v) = s.view.as_mut() { // PROGRAMS page: moving a knob picks its cell
                        if v.sel != k { cells_dirty[v.sel] = true; v.sel = k; v.armed = false; cells_dirty[k] = true; header_dirty = true; }
                        s.knobs[k].raw = Some(raw);
                        continue;
                    }
                    let pos = raw as f32 / 16383.0;
                    if let Some(Some(p)) = s.params.get_mut(slot) {
                        if !kn.picked {
                            let crossed = kn.raw.map_or(false, |r| (r as f32 / 16383.0 - p.value).signum() != (pos - p.value).signum());
                            if crossed || (pos - p.value).abs() <= PICKUP_TOL { kn.picked = true; println!("knob {:2} picked up {}", k + 1, p.name); }
                        }
                        if kn.picked { p.value = pos; p.dirty = true; }
                    }
                    let relabel = s.params.get(slot).and_then(|p| p.as_ref()).is_some_and(|p| p.hint == synthdef::Hint::Scale);
                    kn.raw = Some(raw);
                    s.knobs[k] = kn;
                    cells_dirty[k] = true;
                    let palette = s.params.get(slot).and_then(|p| p.as_ref()).is_some_and(|p| p.hint == synthdef::Hint::Step);
                    if relabel || palette { cells_dirty = [true; 16]; } // notes shown elsewhere depend on it
                }
                midi::Ev::Button(cc, down) => {
                    let n = cc as usize + 1;
                    let Some(b) = s.buttons.iter_mut().find(|b| b.map.n == n) else { continue };
                    let send_val = match (b.map.mode, down) {
                        (synthdef::Mode::Toggle, true) => { b.on = !b.on; Some(b.on) }
                        (synthdef::Mode::Toggle, false) => None,
                        (synthdef::Mode::Hold, d) => { if b.on == d { None } else { b.on = d; Some(d) } }
                        (synthdef::Mode::Trig, d) => { b.on = d; if d { Some(true) } else { None } }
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
        for p in s.params.iter_mut().flatten() {
            if p.dirty && now.duration_since(p.last_sent) >= SEND_INTERVAL {
                send(osc::msg("/n_set", &[Arg::I(node), Arg::S(&p.name), Arg::F(p.value)]));
                p.dirty = false; p.last_sent = now;
                if verbose { println!("{} = {:.4}", p.name, p.value); }
            }
        }
        if spawn && now.duration_since(last_watch) >= WATCH_INTERVAL {
            last_watch = now;
            let key = watch_key(&synthdefs, &s.def);
            if key != watched && key.1.is_some() {
                watched = key.clone();
                let carry = s.carry();
                match swap(&mut s, &synthdefs, &key.0, &carry, &mut node, &send, now) {
                    Err(e) => eprintln!("reload: {e}"),
                    Ok(()) => { header_dirty = true; cells_dirty = [true; 16]; }
                }
            }
        }
        if let Some(f) = fbuf.as_mut() {
            if now.duration_since(last_draw) >= DRAW_INTERVAL && (header_dirty || cells_dirty.contains(&true)) {
                if header_dirty { draw_header(f, &s); header_dirty = false; }
                for k in 0..16 {
                    if !cells_dirty[k] { continue; }
                    match &s.view { Some(v) => draw_prog_cell(f, &s, v, k), None => draw_cell(f, &s, k) }
                    cells_dirty[k] = false;
                }
                f.flush();
                last_draw = now;
            }
        }
    }
}

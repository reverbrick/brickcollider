//! bcknobs: 16 absolute 14-bit MIDI knobs -> OSC /n_set on a running scsynth synth.
//!
//! Headless first step of Phase 4 (no display yet). All parameter state lives in
//! scsynth; this program only forwards knob moves, with:
//!   - 14-bit pairing: MSB on CC n (0..31), LSB on CC n+32 (OpenDeck sends MSB first)
//!   - deadband against low-bit jitter, and a <=100 msg/s per-knob send rate
//!   - pickup (soft takeover): a knob only takes control once it crosses the
//!     parameter's current value, so nothing jumps on start
//!
//! Usage: bcknobs [--dev /dev/snd/midiC1D0] [--port 57110] [--node 3000] [--spawn bc_perf]
use std::fs::File;
use std::io::Read;
use std::net::UdpSocket;
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// Physical knob (1..16, rows of 4 from the top left) -> CC number (MSB). On the
/// OpenDeck pico_pe the CC counts down: knob 1 = CC 15 ... knob 16 = CC 0.
/// docs/phase4/README.md
const KNOB_CC: [u8; 16] = [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0];

/// Knob -> (bc_perf control, default value). Controls are 0..1 in bc_perf.
/// `None` = unassigned. Defaults mirror examples/tests/synthdefs.scd.
const KNOB_PARAM: [Option<(&str, f32)>; 16] = [
    Some(("filter", 0.5)), Some(("resonance", 0.2)), Some(("delay", 0.3)), Some(("feedback", 0.4)),
    Some(("amp", 0.2)), None, None, None,
    None, None, None, None,
    None, None, None, None,
];

const DEADBAND: u16 = 6; // of 16383 (~0.04%)
const PICKUP_TOL: f32 = 0.02; // knob within 2% of the value also picks up
const MIN_INTERVAL: Duration = Duration::from_millis(10); // <=100 msgs/s per knob

/// MIDI byte stream -> (cc, 14-bit value) events. Handles running status and an
/// MSB that arrives without its LSB (reuses the last LSB for that CC).
struct Midi14 {
    status: u8,
    data: Vec<u8>,
    msb: [u8; 32],
    lsb: [u8; 32],
    pending: Option<u8>, // CC whose MSB is waiting for its LSB
}

impl Midi14 {
    fn new() -> Self {
        Midi14 { status: 0, data: Vec::with_capacity(2), msb: [0; 32], lsb: [0; 32], pending: None }
    }

    fn feed(&mut self, b: u8, out: &mut Vec<(u8, u16)>) {
        if b >= 0xF8 { return; } // realtime bytes may appear anywhere
        if b & 0x80 != 0 { self.status = b; self.data.clear(); return; }
        if self.status & 0xF0 != 0xB0 { return; } // only control change
        self.data.push(b);
        if self.data.len() < 2 { return; }
        let (cc, val) = (self.data[0], self.data[1]);
        self.data.clear(); // keep status: running status
        match cc {
            0..=31 => {
                if let Some(p) = self.pending.take() { out.push((p, self.value(p))); }
                self.msb[cc as usize] = val;
                self.pending = Some(cc);
            }
            32..=63 => {
                let c = cc - 32;
                self.lsb[c as usize] = val;
                if self.pending == Some(c) { self.pending = None; }
                out.push((c, self.value(c)));
            }
            _ => {}
        }
    }

    fn value(&self, cc: u8) -> u16 { (self.msb[cc as usize] as u16) << 7 | self.lsb[cc as usize] as u16 }
}

fn osc_pad(buf: &mut Vec<u8>, s: &str) {
    buf.extend_from_slice(s.as_bytes());
    buf.push(0);
    while buf.len() % 4 != 0 { buf.push(0); }
}

/// Build an OSC message. Args: i = int32, f = float32, s = string.
enum Arg<'a> { I(i32), F(f32), S(&'a str) }
fn osc(addr: &str, args: &[Arg]) -> Vec<u8> {
    let mut b = Vec::with_capacity(64);
    osc_pad(&mut b, addr);
    let tags: String = std::iter::once(',').chain(args.iter().map(|a| match a { Arg::I(_) => 'i', Arg::F(_) => 'f', Arg::S(_) => 's' })).collect();
    osc_pad(&mut b, &tags);
    for a in args {
        match a {
            Arg::I(v) => b.extend_from_slice(&v.to_be_bytes()),
            Arg::F(v) => b.extend_from_slice(&v.to_be_bytes()),
            Arg::S(s) => osc_pad(&mut b, s),
        }
    }
    b
}

struct Knob {
    param: Option<(&'static str, f32)>,
    value: f32,       // parameter value as scsynth has it (last sent / default)
    raw: Option<u16>, // last raw knob position
    picked: bool,
    dirty: bool,
    last_sent: Instant,
}

fn find_midi_dev() -> Option<String> {
    let mut devs: Vec<String> = std::fs::read_dir("/dev/snd").ok()?
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|n| n.starts_with("midiC") && n.ends_with("D0"))
        .map(|n| format!("/dev/snd/{n}")).collect();
    devs.sort();
    devs.into_iter().next()
}

fn main() {
    let mut dev = None; let mut port = 57110u16; let mut node = 3000i32; let mut spawn: Option<String> = None;
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--dev" => dev = it.next(),
            "--port" => port = it.next().and_then(|v| v.parse().ok()).unwrap_or(port),
            "--node" => node = it.next().and_then(|v| v.parse().ok()).unwrap_or(node),
            "--spawn" => spawn = it.next(),
            _ => { eprintln!("usage: bcknobs [--dev PATH] [--port N] [--node N] [--spawn SYNTHDEF]"); std::process::exit(2); }
        }
    }
    let dev = dev.or_else(find_midi_dev).unwrap_or_else(|| { eprintln!("no MIDI device in /dev/snd"); std::process::exit(1) });

    let sock = UdpSocket::bind("127.0.0.1:0").expect("udp bind");
    let target = format!("127.0.0.1:{port}");
    let send = |m: Vec<u8>| { let _ = sock.send_to(&m, &target); };

    if let Some(def) = &spawn {
        // default group (scsynth alone has only root 0) + the synth, playing
        send(osc("/g_new", &[Arg::I(1), Arg::I(0), Arg::I(0)]));
        send(osc("/s_new", &[Arg::S(def), Arg::I(node), Arg::I(0), Arg::I(1), Arg::S("play"), Arg::F(1.0)]));
        println!("spawned {def} as node {node}");
    }

    let now = Instant::now();
    let mut knobs: Vec<Knob> = KNOB_PARAM.iter().map(|p| Knob {
        param: *p, value: p.map(|(_, d)| d).unwrap_or(0.0), raw: None, picked: false, dirty: false, last_sent: now,
    }).collect();
    let mut cc_to_knob = [usize::MAX; 32];
    for (k, &cc) in KNOB_CC.iter().enumerate() { cc_to_knob[cc as usize] = k; }

    // Reader thread: blocking reads on the raw MIDI device -> channel
    let (tx, rx) = mpsc::channel::<(u8, u16)>();
    let devname = dev.clone();
    std::thread::spawn(move || {
        let mut f = File::open(&devname).unwrap_or_else(|e| { eprintln!("open {devname}: {e}"); std::process::exit(1) });
        let mut p = Midi14::new(); let mut buf = [0u8; 256]; let mut ev = Vec::new();
        loop {
            let n = match f.read(&mut buf) { Ok(0) | Err(_) => { eprintln!("MIDI device closed"); std::process::exit(1) } Ok(n) => n };
            for &b in &buf[..n] { p.feed(b, &mut ev); }
            for e in ev.drain(..) { if tx.send(e).is_err() { return; } }
        }
    });
    println!("bcknobs: {dev} -> udp {target} node {node}; knobs 1-5 = filter resonance delay feedback amp");

    loop {
        match rx.recv_timeout(MIN_INTERVAL) {
            Ok((cc, raw)) => {
                let k = cc_to_knob[cc as usize];
                if k == usize::MAX { continue; }
                let kn = &mut knobs[k];
                if let Some(prev) = kn.raw { if prev.abs_diff(raw) < DEADBAND { continue; } }
                let pos = raw as f32 / 16383.0;
                if !kn.picked {
                    let prev = kn.raw.map(|r| r as f32 / 16383.0);
                    let crossed = prev.map_or(false, |p| (p - kn.value).signum() != (pos - kn.value).signum());
                    if crossed || (pos - kn.value).abs() <= PICKUP_TOL {
                        kn.picked = true;
                        if let Some((name, _)) = kn.param { println!("knob {:2} picked up {name}", k + 1); }
                    }
                }
                kn.raw = Some(raw);
                if kn.picked && kn.param.is_some() { kn.value = pos; kn.dirty = true; }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
        let now = Instant::now();
        for (k, kn) in knobs.iter_mut().enumerate() {
            if kn.dirty && now.duration_since(kn.last_sent) >= MIN_INTERVAL {
                let (name, _) = kn.param.unwrap();
                send(osc("/n_set", &[Arg::I(node), Arg::S(name), Arg::F(kn.value)]));
                kn.dirty = false; kn.last_sent = now;
                if std::env::var_os("BCKNOBS_VERBOSE").is_some() { println!("knob {:2} {name} = {:.4}", k + 1, kn.value); }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn run(bytes: &[u8]) -> Vec<(u8, u16)> { let mut p = Midi14::new(); let mut o = Vec::new(); for &b in bytes { p.feed(b, &mut o); } o }

    #[test] fn pairs_msb_lsb() { assert_eq!(run(&[0xB0, 0x0F, 0x4C, 0xB0, 0x2F, 0x65]), vec![(15, 0x4C << 7 | 0x65)]); }
    #[test] fn running_status() { assert_eq!(run(&[0xB0, 0x03, 0x01, 0x23, 0x02]), vec![(3, 1 << 7 | 2)]); }
    #[test] fn msb_without_lsb_reuses_last_lsb() {
        // MSB for cc3 then MSB for cc2 (no LSB in between): cc3 emitted with last LSB (0)
        assert_eq!(run(&[0xB0, 0x03, 0x00, 0xB0, 0x02, 0x00, 0xB0, 0x22, 0x05]), vec![(3, 0), (2, 5)]);
    }
    #[test] fn ignores_non_cc_and_realtime() { assert_eq!(run(&[0x90, 0x40, 0x7F, 0xF8, 0xB0, 0x00, 0x7F, 0xF8, 0x20, 0x7F]), vec![(0, 16383)]); }
    #[test] fn osc_encoding() {
        let m = osc("/n_set", &[Arg::I(3000), Arg::S("filter"), Arg::F(0.5)]);
        assert_eq!(&m[..8], b"/n_set\0\0"); assert_eq!(&m[8..12], b",isf"); assert_eq!(m.len() % 4, 0);
    }
}

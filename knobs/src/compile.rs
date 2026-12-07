//! Patches from source on the Brick: `<bundle>/patches/<name>.scd` (with its
//! `<name>.map`) is compiled by the bundled headless sclang into
//! `<bundle>/synthdefs/<name>.scsyndef`, the first time it is used and again whenever
//! the source changes. `<name>.stamp` next to the compiled def holds a hash of the
//! source (and map) it was built from, so a def is rebuilt only when the text differs.
//! CI writes the same stamps (`bcknobs --stamp <bundle>`), so the patches it compiled
//! count as built.
//!
//! sclang gets its own UDP port (-u): on its default one it hangs on exit while scsynth
//! and bcknobs are running. A patch with an error never reaches its own `0.exit`, so it
//! is run through WRAPPER, which loads it and exits if it returns (that also flushes
//! sclang's error text); the log is watched for ERROR as well, and LIMIT caps it all.
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, SystemTime};

const LIMIT: Duration = Duration::from_secs(60);
const PORT: &str = "57999";
pub const LOG: &str = "/tmp/brickcollider/compile.log";
const WRAPPER_PATH: &str = "/tmp/brickcollider/compile.scd";
/// sclang WRAPPER <outdir> <patch.scd>: the patch sees argv[0] = outdir as usual, and
/// nowExecutingPath = its own path (for its .map).
const WRAPPER: &str = "(\nvar path = thisProcess.argv[1];\ntry { path.load } { |e| e.reportError };\n\"bcknobs: the patch ended without 0.exit\".postln;\n1.exit;\n)\n";

pub struct Dirs { pub sources: PathBuf, pub defs: PathBuf, pub sclang: PathBuf }

impl Dirs {
    pub fn new(bundle: &Path, defs: &Path) -> Dirs {
        Dirs { sources: bundle.join("patches"), defs: defs.to_path_buf(), sclang: bundle.join("bin").join("sclang") }
    }
    pub fn scd(&self, name: &str) -> PathBuf { self.sources.join(format!("{name}.scd")) }
    fn stamp(&self, name: &str) -> PathBuf { self.defs.join(format!("{name}.stamp")) }
    pub fn can_compile(&self) -> bool { self.sclang.exists() }
}

/// FNV-1a 64 of the source and its map: what a compiled def was built from.
pub fn hash(d: &Dirs, name: &str) -> Option<u64> {
    let scd = std::fs::read(d.scd(name)).ok()?;
    let map = std::fs::read(d.sources.join(format!("{name}.map"))).unwrap_or_default();
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in scd.iter().chain(&[0xff]).chain(map.iter()) { h ^= *b as u64; h = h.wrapping_mul(0x0100_0000_01b3); }
    Some(h)
}

fn read_stamp(d: &Dirs, name: &str) -> Option<u64> {
    let t = std::fs::read_to_string(d.stamp(name)).ok()?;
    u64::from_str_radix(t.trim().strip_prefix("fnv1a64 ")?, 16).ok()
}
fn write_stamp(d: &Dirs, name: &str, h: u64) -> std::io::Result<()> { std::fs::write(d.stamp(name), format!("fnv1a64 {h:016x}\n")) }

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Status { Built, New, Changed, NoSource }

/// Whether `name` needs compiling. A compiled def without a stamp (pushed some other
/// way) is taken as built from the current source.
pub fn status(d: &Dirs, name: &str) -> Status {
    let built = d.defs.join(format!("{name}.scsyndef")).exists();
    let Some(h) = hash(d, name) else { return if built { Status::NoSource } else { Status::New } };
    if !built { return Status::New; }
    match read_stamp(d, name) {
        Some(s) if s == h => Status::Built,
        Some(_) => Status::Changed,
        None => { let _ = write_stamp(d, name, h); Status::Built }
    }
}

/// Every patch with a source (in sources/) or a compiled def with a map (in defs/).
pub fn names(d: &Dirs) -> Vec<String> {
    let list = |dir: &Path, ext: &str| -> Vec<String> {
        std::fs::read_dir(dir).map(|rd| rd.filter_map(|e| e.ok()?.file_name().into_string().ok())
            .filter_map(|n| n.strip_suffix(ext).map(String::from)).collect()).unwrap_or_default()
    };
    let mut v = list(&d.sources, ".scd");
    v.extend(list(&d.defs, ".map").into_iter().filter(|n| d.defs.join(format!("{n}.scsyndef")).exists()));
    v.retain(|n| crate::programs::valid(n) && n != "trash" && n != "old");
    v.sort();
    v.dedup();
    v
}

pub struct Outcome { pub ok: bool, pub lines: Vec<String>, pub secs: f32 }

/// The lines worth showing from a failed compile: each ERROR and what follows it.
pub fn error_lines(log: &str) -> Vec<String> {
    let noise = ["no version information", "cleaning up OSC", "in interpreted text"];
    let lines: Vec<&str> = log.lines().filter(|l| !noise.iter().any(|n| l.contains(n))).collect();
    let mut out = Vec::new();
    for (i, l) in lines.iter().enumerate() {
        if l.contains("ERROR") || l.contains("Parse error") {
            for x in &lines[i..(i + 3).min(lines.len())] {
                let x = x.trim();
                if !x.is_empty() && !out.iter().any(|o: &String| o == x) { out.push(x.to_string()); }
            }
        }
        if out.len() >= 9 { break; }
    }
    out
}

/// Compile `name` (blocking: run it on a thread). On success the map is copied next
/// to the def and the stamp written.
pub fn run(d: &Dirs, name: &str) -> Outcome {
    let t0 = Instant::now();
    let fail = |lines: Vec<String>| Outcome { ok: false, lines, secs: t0.elapsed().as_secs_f32() };
    let Some(h) = hash(d, name) else { return fail(vec![format!("NO SOURCE {name}.scd")]) };
    if !d.can_compile() { return fail(vec!["NO SCLANG IN THIS BUNDLE".into()]); }
    let _ = std::fs::create_dir_all(Path::new(LOG).parent().unwrap());
    let Ok(log) = std::fs::File::create(LOG) else { return fail(vec![format!("CANNOT WRITE {LOG}")]) };
    let Ok(log2) = log.try_clone() else { return fail(vec!["LOG".into()]) };
    let started = SystemTime::now();
    if std::fs::write(WRAPPER_PATH, WRAPPER).is_err() { return fail(vec![format!("CANNOT WRITE {WRAPPER_PATH}")]); }
    let child = Command::new(&d.sclang).args(["-u", PORT, WRAPPER_PATH]).arg(&d.defs).arg(d.scd(name))
        .current_dir(&d.sources).stdin(Stdio::null()).stdout(log).stderr(log2).spawn();
    let mut child = match child { Ok(c) => c, Err(e) => return fail(vec![format!("SCLANG: {e}")]) };
    let mut errored: Option<Instant> = None;
    let mut ending: Option<Instant> = None; // "cleaning up OSC": the script is done
    loop {
        if let Ok(Some(_)) = child.try_wait() { break; }
        // sclang sometimes hangs in its own shutdown after the work is done (seen in CI
        // and on the Brick): stop it shortly after it says it is cleaning up
        if ending.is_some_and(|t| t.elapsed() > Duration::from_millis(500)) { let _ = child.kill(); let _ = child.wait(); break; }
        if t0.elapsed() > LIMIT { let _ = child.kill(); let _ = child.wait(); return fail(vec![format!("TIMED OUT AFTER {} S", LIMIT.as_secs())]); }
        if let Ok(t) = std::fs::read_to_string(LOG) {
            if errored.is_none() && t.contains("ERROR") { errored = Some(Instant::now()); }
            if ending.is_none() && t.contains("cleaning up OSC") { ending = Some(Instant::now()); }
        }
        // an error: give sclang a moment to print the rest, then stop it
        if errored.is_some_and(|t| t.elapsed() > Duration::from_millis(400)) { let _ = child.kill(); let _ = child.wait(); break; }
        std::thread::sleep(Duration::from_millis(100));
    }
    let text = std::fs::read_to_string(LOG).unwrap_or_default();
    let def = d.defs.join(format!("{name}.scsyndef"));
    let fresh = std::fs::metadata(&def).and_then(|m| m.modified()).is_ok_and(|m| m >= started);
    if errored.is_some() || !fresh {
        let mut lines = error_lines(&text);
        if lines.is_empty() { lines.push(if fresh { "SCLANG REPORTED AN ERROR".into() } else { format!("NO {name}.scsyndef WRITTEN") }); }
        return fail(lines);
    }
    let map = d.sources.join(format!("{name}.map"));
    if map.exists() { let _ = std::fs::copy(&map, d.defs.join(format!("{name}.map"))); }
    let _ = write_stamp(d, name, h);
    Outcome { ok: true, lines: vec![], secs: t0.elapsed().as_secs_f32() }
}

/// For CI: stamp every source whose def was compiled (`bcknobs --stamp <bundle>`).
pub fn stamp_all(d: &Dirs) -> usize {
    let mut n = 0;
    for name in names(d) {
        if let (Some(h), true) = (hash(d, &name), d.defs.join(format!("{name}.scsyndef")).exists()) {
            if write_stamp(d, &name, h).is_ok() { n += 1; }
        }
    }
    n
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn stamps_and_status() {
        let root = std::env::temp_dir().join(format!("bccomp-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let d = Dirs { sources: root.join("patches"), defs: root.join("synthdefs"), sclang: root.join("bin/sclang") };
        std::fs::create_dir_all(&d.sources).unwrap();
        std::fs::create_dir_all(&d.defs).unwrap();
        std::fs::write(d.scd("bc_a"), "a").unwrap();
        assert_eq!(status(&d, "bc_a"), Status::New);
        std::fs::write(d.defs.join("bc_a.scsyndef"), "x").unwrap();
        assert_eq!(status(&d, "bc_a"), Status::Built); // adopted: stamp written
        std::fs::write(d.sources.join("bc_a.map"), "filter").unwrap();
        assert_eq!(status(&d, "bc_a"), Status::Changed); // the map counts too
        std::fs::write(d.defs.join("bc_b.scsyndef"), "x").unwrap();
        std::fs::write(d.defs.join("bc_b.map"), "x").unwrap();
        assert_eq!(status(&d, "bc_b"), Status::NoSource);
        assert_eq!(names(&d), vec!["bc_a".to_string(), "bc_b".to_string()]);
        assert_eq!(stamp_all(&d), 1);
        assert_eq!(status(&d, "bc_a"), Status::Built);
        let out = run(&d, "bc_a");
        assert!(!out.ok && out.lines == vec!["NO SCLANG IN THIS BUNDLE".to_string()]);
        let _ = std::fs::remove_dir_all(&root);
    }
    #[test] fn errors() {
        let log = "compiling class library...\nERROR: Parse error in file 'x.scd'\n  line 12 char 5:\n  foo bar\n-----\nother\nERROR: Message 'ar' not understood.\nRECEIVER:\n";
        let e = error_lines(log);
        assert_eq!(e[0], "ERROR: Parse error in file 'x.scd'");
        assert!(e.contains(&"ERROR: Message 'ar' not understood.".to_string()) && e.len() <= 9);
    }
}

#[cfg(test)]
mod live {
    // BC_SCLANG=/path/to/sclang cargo test live -- --ignored --nocapture
    use super::*;
    #[test] #[ignore] fn compiles_and_reports_errors() {
        let Some(sc) = std::env::var_os("BC_SCLANG") else { return };
        let root = std::env::temp_dir().join(format!("bclive-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let d = Dirs { sources: root.join("patches"), defs: root.join("synthdefs"), sclang: PathBuf::from(sc) };
        std::fs::create_dir_all(&d.sources).unwrap(); std::fs::create_dir_all(&d.defs).unwrap();
        let repo = Path::new(env!("CARGO_MANIFEST_DIR")).join("../patches");
        std::fs::copy(repo.join("bc_drone.scd"), d.scd("bc_drone")).unwrap();
        std::fs::copy(repo.join("bc_drone.map"), d.sources.join("bc_drone.map")).unwrap();
        let out = run(&d, "bc_drone");
        println!("ok {} in {:.1} s {:?}", out.ok, out.secs, out.lines);
        assert!(out.ok && status(&d, "bc_drone") == Status::Built && d.defs.join("bc_drone.map").exists());
        std::fs::write(d.scd("bc_bad"), "(\nSynthDef(\\bc_bad, { Out.ar(0, SinOsc.ar(440) * ) }).writeDefFile(thisProcess.argv[0]);\n0.exit;\n)\n").unwrap();
        let out = run(&d, "bc_bad");
        println!("bad: ok {} in {:.1} s", out.ok, out.secs);
        for l in &out.lines { println!("  | {l}"); }
        assert!(!out.ok && out.secs < 20.0 && !out.lines.is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }
}

//! Patches and their sets: 16 patch slots, each a patch (SynthDef) with 16 stored
//! sets of its values, in `<bundle>/programs/PP/`:
//!
//! ```text
//! programs/01/patch.txt   def bc_perf        (which patch this slot plays)
//! programs/01/03.prog     def bc_perf        (set 3: values by name)
//!                         filter 0.5
//!                         p1 0.0524
//!                         freeze 0
//! ```
//!
//! Plain text, so they can be written or edited on the Mac too. Several slots may
//! hold the same patch (two banks of 16 sets for bc_perf, say).
use std::path::{Path, PathBuf};

pub const COUNT: usize = 16;

#[derive(Clone, PartialEq, Debug)]
pub struct Program { pub def: String, pub values: Vec<(String, f32)> }

pub fn slot_dir(dir: &Path, p: usize) -> PathBuf { dir.join(format!("{:02}", p + 1)) }
pub fn path(dir: &Path, p: usize, n: usize) -> PathBuf { slot_dir(dir, p).join(format!("{:02}.prog", n + 1)) }

pub fn parse(text: &str) -> Option<Program> {
    let mut def = None;
    let mut values = Vec::new();
    for l in text.lines().map(|l| l.split('#').next().unwrap_or("").trim()).filter(|l| !l.is_empty()) {
        let (k, v) = l.split_once(char::is_whitespace)?;
        let v = v.trim();
        if k == "def" { def = Some(v.to_string()); } else if let Ok(v) = v.parse::<f32>() { values.push((k.to_string(), v)); }
    }
    Some(Program { def: def?, values })
}

pub fn format(p: &Program) -> String {
    let mut s = format!("def {}\n", p.def);
    for (k, v) in &p.values { s.push_str(&format!("{k} {v}\n")); }
    s
}

/// Write via a temp file and rename: no half-written file if power goes.
pub fn write_atomic(path: &Path, text: &str) -> std::io::Result<()> {
    if let Some(d) = path.parent() { std::fs::create_dir_all(d)?; }
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, text)?;
    std::fs::rename(tmp, path)
}

fn read(path: &Path) -> Option<Program> { parse(&std::fs::read_to_string(path).ok()?) }

/// Set n of patch slot p.
pub fn load(dir: &Path, p: usize, n: usize) -> Option<Program> { read(&path(dir, p, n)) }
pub fn save(dir: &Path, p: usize, n: usize, prog: &Program) -> std::io::Result<()> { write_atomic(&path(dir, p, n), &format(prog)) }

/// Which sets of patch slot p are stored.
pub fn sets(dir: &Path, p: usize) -> Vec<bool> { (0..COUNT).map(|n| path(dir, p, n).exists()).collect() }

/// The patch (def name) of slot p.
pub fn patch_def(dir: &Path, p: usize) -> Option<String> { read(&slot_dir(dir, p).join("patch.txt")).map(|p| p.def) }
pub fn patches(dir: &Path) -> Vec<Option<String>> { (0..COUNT).map(|p| patch_def(dir, p)).collect() }

/// The set last loaded or stored in slot p (kept in its patch.txt).
pub fn last_set(dir: &Path, p: usize) -> Option<usize> {
    let v = read(&slot_dir(dir, p).join("patch.txt"))?.values.into_iter().find(|(k, _)| k == "set")?.1;
    (v >= 1.0).then(|| v as usize - 1).filter(|&n| n < COUNT)
}
pub fn set_last(dir: &Path, p: usize, n: usize) -> std::io::Result<()> {
    let Some(def) = patch_def(dir, p) else { return Ok(()) };
    write_atomic(&slot_dir(dir, p).join("patch.txt"), &format(&Program { def, values: vec![("set".into(), (n + 1) as f32)] }))
}

/// The first slot holding `def`.
pub fn find(dir: &Path, def: &str) -> Option<usize> { patches(dir).iter().position(|d| d.as_deref() == Some(def)) }

/// Put `def` in slot p. If the slot held another patch, its sets are moved to
/// programs/trash/PP-<time>/ (not deleted).
pub fn assign(dir: &Path, p: usize, def: &str) -> std::io::Result<()> {
    if patch_def(dir, p).is_some_and(|d| d != def) && sets(dir, p).contains(&true) {
        let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
        let trash = dir.join("trash");
        std::fs::create_dir_all(&trash)?;
        std::fs::rename(slot_dir(dir, p), trash.join(format!("{:02}-{secs}", p + 1)))?;
    }
    write_atomic(&slot_dir(dir, p).join("patch.txt"), &format(&Program { def: def.into(), values: vec![] }))
}

/// At start: on the first run (no slot has a patch), move old-style programs
/// (programs/NN.prog, one list for all patches) into slots by patch (old files go to
/// programs/old/). Then, every run, put each `available` patch that is in no slot yet
/// into the next free slot, so newly installed patches show up on PATCHES.
pub fn setup(dir: &Path, available: &[String]) -> std::io::Result<()> {
    let mut order: Vec<String> = Vec::new();
    if patches(dir).iter().any(|p| p.is_some()) { return add_new(dir, available); }
    let mut count = [0usize; COUNT];
    for n in 0..COUNT {
        let old = dir.join(format!("{:02}.prog", n + 1));
        let Some(prog) = read(&old) else { continue };
        let slot = match order.iter().position(|d| *d == prog.def) {
            Some(i) => i,
            None if order.len() < COUNT => { order.push(prog.def.clone()); assign(dir, order.len() - 1, &prog.def)?; order.len() - 1 }
            None => continue,
        };
        save(dir, slot, count[slot], &prog)?;
        count[slot] += 1;
        std::fs::create_dir_all(dir.join("old"))?;
        std::fs::rename(&old, dir.join("old").join(format!("{:02}.prog", n + 1)))?;
    }
    add_new(dir, available)
}

fn add_new(dir: &Path, available: &[String]) -> std::io::Result<()> {
    let slots = patches(dir);
    let mut free = slots.iter().enumerate().filter(|(_, d)| d.is_none()).map(|(i, _)| i);
    for def in available.iter().filter(|d| !slots.contains(&Some(d.to_string()))) {
        let Some(p) = free.next() else { break };
        assign(dir, p, def)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn roundtrip() {
        let p = Program { def: "bc_perf".into(), values: vec![("filter".into(), 0.5), ("p1".into(), 0.0524)] };
        assert_eq!(parse(&format(&p)), Some(p));
        assert_eq!(parse("# no def\nfilter 0.5"), None);
        assert_eq!(parse("def x\nbad line here\n").map(|p| p.values.len()), Some(0));
    }
    #[test] fn slots_setup_and_assign() {
        let dir = std::env::temp_dir().join(format!("bcprog-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let prog = |d: &str, v: f32| Program { def: d.into(), values: vec![("x".into(), v)] };
        std::fs::write(dir.join("01.prog"), format(&prog("bc_perf", 0.1))).unwrap();
        std::fs::write(dir.join("02.prog"), format(&prog("bc_drone", 0.2))).unwrap();
        std::fs::write(dir.join("05.prog"), format(&prog("bc_perf", 0.5))).unwrap();
        setup(&dir, &["bc_perf".into(), "bc_drift".into()]).unwrap();
        let p = patches(&dir);
        assert_eq!(p[..4], [Some("bc_perf".into()), Some("bc_drone".into()), Some("bc_drift".into()), None]);
        assert_eq!(load(&dir, 0, 1), Some(prog("bc_perf", 0.5)));
        assert_eq!(load(&dir, 1, 0), Some(prog("bc_drone", 0.2)));
        assert!(dir.join("old/05.prog").exists() && !dir.join("05.prog").exists());
        setup(&dir, &["bc_perf".into(), "bc_new".into()]).unwrap(); // a new patch: next free slot
        assert_eq!(patch_def(&dir, 3).as_deref(), Some("bc_new"));
        assert_eq!(patch_def(&dir, 4), None);
        set_last(&dir, 0, 1).unwrap();
        assert_eq!(last_set(&dir, 0), Some(1));
        assert_eq!(find(&dir, "bc_drone"), Some(1));
        assign(&dir, 0, "bc_drift").unwrap(); // other patch: its sets go to trash
        assert_eq!(patch_def(&dir, 0).as_deref(), Some("bc_drift"));
        assert_eq!(sets(&dir, 0), vec![false; COUNT]);
        assert_eq!(std::fs::read_dir(dir.join("trash")).unwrap().count(), 1);
        let _ = std::fs::remove_dir_all(&dir);
    }
}

//! Patches and their sets: every installed patch (SynthDef with a map) has 16 stored
//! sets of its values, in `<bundle>/programs/<patch>/`:
//!
//! ```text
//! programs/bc_perf/patch.txt   def bc_perf        (which set was used last)
//!                              set 3
//! programs/bc_perf/03.prog     def bc_perf        (set 3: values by name)
//!                              filter 0.5
//!                              p1 0.0524
//! programs/last.txt            def bc_perf        (the patch to start with)
//! ```
//!
//! Plain text, so they can be written or edited on the Mac too. There is no limit on
//! the number of patches: the PATCHES list shows every installed one.
use std::path::{Path, PathBuf};

pub const COUNT: usize = 16;

#[derive(Clone, PartialEq, Debug)]
pub struct Program { pub def: String, pub values: Vec<(String, f32)> }

/// A def name that is safe as a folder name.
pub fn valid(def: &str) -> bool { !def.is_empty() && def.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') }

pub fn patch_dir(dir: &Path, def: &str) -> PathBuf { dir.join(def) }
pub fn path(dir: &Path, def: &str, n: usize) -> PathBuf { patch_dir(dir, def).join(format!("{:02}.prog", n + 1)) }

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

/// Set n of patch `def`.
pub fn load(dir: &Path, def: &str, n: usize) -> Option<Program> { if valid(def) { read(&path(dir, def, n)) } else { None } }
pub fn save(dir: &Path, def: &str, n: usize, prog: &Program) -> std::io::Result<()> {
    if !valid(def) { return Err(std::io::Error::other(format!("bad patch name {def:?}"))); }
    write_atomic(&path(dir, def, n), &format(prog))
}

/// Which sets of `def` are stored.
pub fn sets(dir: &Path, def: &str) -> Vec<bool> { (0..COUNT).map(|n| valid(def) && path(dir, def, n).exists()).collect() }

/// The set of `def` last loaded or stored (kept in its patch.txt).
pub fn last_set(dir: &Path, def: &str) -> Option<usize> {
    if !valid(def) { return None; }
    let v = read(&patch_dir(dir, def).join("patch.txt"))?.values.into_iter().find(|(k, _)| k == "set")?.1;
    (v >= 1.0).then(|| v as usize - 1).filter(|&n| n < COUNT)
}
pub fn set_last(dir: &Path, def: &str, n: usize) -> std::io::Result<()> {
    if !valid(def) { return Ok(()); }
    write_atomic(&patch_dir(dir, def).join("patch.txt"), &format(&Program { def: def.into(), values: vec![("set".into(), (n + 1) as f32)] }))
}

/// The patch to start with (the one last loaded).
pub fn last_patch(dir: &Path) -> Option<String> { read(&dir.join("last.txt")).map(|p| p.def).filter(|d| valid(d)) }
pub fn set_last_patch(dir: &Path, def: &str) -> std::io::Result<()> {
    write_atomic(&dir.join("last.txt"), &format(&Program { def: def.into(), values: vec![] }))
}

fn secs() -> u64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs()) }

/// Put `prog` in the first free set of its patch; false if all 16 are taken.
fn add_set(dir: &Path, prog: &Program) -> std::io::Result<bool> {
    let Some(n) = sets(dir, &prog.def).iter().position(|&x| !x) else { return Ok(false) };
    save(dir, &prog.def, n, prog)?;
    Ok(true)
}

/// At start: move older layouts to folders by patch name. Nothing is deleted:
/// - numbered slot folders (`programs/03/`, from when there were 16 patch slots) are
///   renamed to their patch; a second slot of the same patch adds its sets to the free
///   sets of the first, and what does not fit goes to `programs/trash/`;
/// - the oldest flat `programs/NN.prog` files go into their patch's free sets
///   (originals to `programs/old/`);
/// - the slot to resume (`slot_patch` in system.txt) becomes last.txt.
pub fn migrate(dir: &Path) -> std::io::Result<()> {
    if !dir.exists() { return Ok(()); }
    let slot_dir = |p: usize| dir.join(format!("{:02}", p + 1));
    let resume = read(&dir.join("system.txt")).and_then(|p| p.values.iter().find(|(k, _)| k == "slot_patch").map(|(_, v)| *v as usize));
    for p in 0..COUNT {
        let sd = slot_dir(p);
        let Some(def) = read(&sd.join("patch.txt")).map(|x| x.def).filter(|d| valid(d)) else { continue };
        if resume == Some(p + 1) && !dir.join("last.txt").exists() { set_last_patch(dir, &def)?; }
        let target = patch_dir(dir, &def);
        if !target.exists() { std::fs::rename(&sd, &target)?; continue; }
        let mut left = false;
        for n in 0..COUNT {
            let f = sd.join(format!("{:02}.prog", n + 1));
            let Some(mut prog) = read(&f) else { continue };
            prog.def = def.clone();
            if add_set(dir, &prog)? { std::fs::remove_file(&f)?; } else { left = true; }
        }
        if left {
            std::fs::create_dir_all(dir.join("trash"))?;
            std::fs::rename(&sd, dir.join("trash").join(format!("{:02}-{}", p + 1, secs())))?;
        } else {
            std::fs::remove_dir_all(&sd)?; // only its patch.txt is left
        }
    }
    for n in 0..COUNT {
        let old = dir.join(format!("{:02}.prog", n + 1));
        let Some(prog) = read(&old).filter(|p| valid(&p.def)) else { continue };
        if !add_set(dir, &prog)? { continue; }
        std::fs::create_dir_all(dir.join("old"))?;
        std::fs::rename(&old, dir.join("old").join(format!("{:02}.prog", n + 1)))?;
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
        assert!(valid("bc_perf") && !valid("../x") && !valid(""));
    }
    #[test] fn migrate_slots() {
        let dir = std::env::temp_dir().join(format!("bcprog-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let prog = |d: &str, v: f32| Program { def: d.into(), values: vec![("x".into(), v)] };
        let put = |rel: &str, p: &Program| write_atomic(&dir.join(rel), &format(p)).unwrap();
        // slot 01: bc_perf with sets 1-2; slot 02: bc_try; slot 04: bc_try again (set 1)
        put("01/patch.txt", &Program { def: "bc_perf".into(), values: vec![("set".into(), 2.0)] });
        put("01/01.prog", &prog("bc_perf", 0.1));
        put("01/02.prog", &prog("bc_perf", 0.2));
        put("02/patch.txt", &prog("bc_try", 0.0));
        put("02/01.prog", &prog("bc_try", 0.3));
        put("04/patch.txt", &prog("bc_try", 0.0));
        put("04/01.prog", &prog("bc_try", 0.4));
        put("07.prog", &prog("bc_drone", 0.7)); // oldest layout
        put("system.txt", &Program { def: "system".into(), values: vec![("slot_patch".into(), 4.0)] });
        migrate(&dir).unwrap();
        assert_eq!(load(&dir, "bc_perf", 1), Some(prog("bc_perf", 0.2)));
        assert_eq!(last_set(&dir, "bc_perf"), Some(1));
        assert_eq!(load(&dir, "bc_try", 0), Some(prog("bc_try", 0.3)));
        assert_eq!(load(&dir, "bc_try", 1), Some(prog("bc_try", 0.4))); // merged
        assert_eq!(load(&dir, "bc_drone", 0), Some(prog("bc_drone", 0.7)));
        assert!(!dir.join("01").exists() && !dir.join("04").exists() && dir.join("old/07.prog").exists());
        assert_eq!(last_patch(&dir).as_deref(), Some("bc_try"));
        migrate(&dir).unwrap(); // a second run changes nothing
        assert_eq!(sets(&dir, "bc_try").iter().filter(|&&x| x).count(), 2);
        save(&dir, "bc_new", 5, &prog("bc_new", 1.0)).unwrap();
        set_last(&dir, "bc_new", 5).unwrap();
        assert_eq!(last_set(&dir, "bc_new"), Some(5));
        assert!(save(&dir, "../evil", 0, &prog("x", 0.0)).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }
}

//! Programs: 16 stored snapshots of a patch and its values, in `<bundle>/programs/NN.prog`.
//! Plain text, so they can be written or edited on the Mac too:
//!
//! ```text
//! def bc_perf
//! filter 0.5
//! p1 0.0524
//! freeze 0
//! ```
//!
//! Loading a program whose def differs from the running one switches the patch.
use std::path::{Path, PathBuf};

pub const COUNT: usize = 16;

#[derive(Clone, PartialEq, Debug)]
pub struct Program { pub def: String, pub values: Vec<(String, f32)> }

pub fn path(dir: &Path, n: usize) -> PathBuf { dir.join(format!("{:02}.prog", n + 1)) }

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

pub fn load(dir: &Path, n: usize) -> Option<Program> { parse(&std::fs::read_to_string(path(dir, n)).ok()?) }

pub fn save(dir: &Path, n: usize, p: &Program) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    let tmp = dir.join(".tmp.prog");
    std::fs::write(&tmp, format(p))?;
    std::fs::rename(tmp, path(dir, n)) // no half-written program if power goes
}

/// The def name of every stored program, for the PROGRAMS page.
pub fn list(dir: &Path) -> Vec<Option<String>> { (0..COUNT).map(|n| load(dir, n).map(|p| p.def)).collect() }

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn roundtrip() {
        let p = Program { def: "bc_perf".into(), values: vec![("filter".into(), 0.5), ("p1".into(), 0.0524)] };
        assert_eq!(parse(&format(&p)), Some(p));
        assert_eq!(parse("# no def\nfilter 0.5"), None);
        assert_eq!(parse("def x\nbad line here\n").map(|p| p.values.len()), Some(0));
    }
}

//! Read control names and defaults from a compiled SynthDef (SCgf v1/v2), and
//! the optional knob layout file `<def>.map` next to it: whitespace-separated
//! control names in knob order, `-` for an empty knob.
use std::path::Path;

pub struct Def { pub name: String, pub controls: Vec<(String, f32)> }

struct R<'a> { b: &'a [u8], p: usize }
impl<'a> R<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> { let s = self.b.get(self.p..self.p + n)?; self.p += n; Some(s) }
    fn i16(&mut self) -> Option<i32> { Some(i16::from_be_bytes(self.take(2)?.try_into().ok()?) as i32) }
    fn i32(&mut self) -> Option<i32> { Some(i32::from_be_bytes(self.take(4)?.try_into().ok()?)) }
    fn f32(&mut self) -> Option<f32> { Some(f32::from_be_bytes(self.take(4)?.try_into().ok()?)) }
    fn pstr(&mut self) -> Option<String> { let n = self.take(1)?[0] as usize; Some(String::from_utf8_lossy(self.take(n)?).into_owned()) }
}

/// First SynthDef in the file.
pub fn parse(b: &[u8]) -> Option<Def> {
    let mut r = R { b, p: 0 };
    if r.take(4)? != b"SCgf" { return None; }
    let v2 = r.i32()? >= 2;
    let _ndefs = r.i16()?;
    let name = r.pstr()?;
    let int = |r: &mut R| -> Option<i32> { if v2 { r.i32() } else { r.i16() } };
    let nconst = int(&mut r)?;
    r.take(nconst.max(0) as usize * 4)?;
    let np = int(&mut r)?;
    let init: Vec<f32> = (0..np).map(|_| r.f32()).collect::<Option<_>>()?;
    let nnames = int(&mut r)?;
    let mut named = Vec::new();
    for _ in 0..nnames { let n = r.pstr()?; named.push((int(&mut r)?, n)); }
    named.sort_by_key(|(i, _)| *i);
    let controls = named.into_iter().filter_map(|(i, n)| Some((n, *init.get(i as usize)?))).collect();
    Some(Def { name, controls })
}

/// Controls driven by buttons or routing, never put on a knob.
pub const NOT_KNOBS: [&str; 4] = ["out", "play", "freeze", "gate"];

/// Knob layout: up to 16 per page. Each slot is (control name, default).
pub fn layout(def: &Def, map: Option<&str>) -> Vec<Option<(String, f32)>> {
    let find = |n: &str| def.controls.iter().find(|(c, _)| c == n).cloned();
    match map {
        Some(text) => text.split_whitespace().map(|t| if t == "-" { None } else { find(t) }).collect(),
        None => def.controls.iter().filter(|(n, _)| !NOT_KNOBS.contains(&n.as_str())).cloned().map(Some).collect(),
    }
}

pub fn load(dir: &Path, name: &str) -> Result<(Def, Vec<Option<(String, f32)>>), String> {
    let path = dir.join(format!("{name}.scsyndef"));
    let bytes = std::fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    let def = parse(&bytes).ok_or_else(|| format!("{}: not a SynthDef", path.display()))?;
    let map = std::fs::read_to_string(dir.join(format!("{name}.map"))).ok();
    let lay = layout(&def, map.as_deref());
    Ok((def, lay))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn pstr(b: &mut Vec<u8>, s: &str) { b.push(s.len() as u8); b.extend_from_slice(s.as_bytes()); }
    fn fake() -> Vec<u8> {
        let mut b = b"SCgf".to_vec();
        b.extend(2i32.to_be_bytes()); b.extend(1i16.to_be_bytes());
        pstr(&mut b, "bc_perf");
        b.extend(1i32.to_be_bytes()); b.extend(1.0f32.to_be_bytes());          // constants
        b.extend(4i32.to_be_bytes());
        for v in [0.0f32, 0.2, 0.0, 0.5] { b.extend(v.to_be_bytes()); }         // initial values
        b.extend(4i32.to_be_bytes());
        for (n, i) in [("amp", 1), ("out", 0), ("filter", 3), ("play", 2)] { pstr(&mut b, n); b.extend((i as i32).to_be_bytes()); }
        b.extend([0u8; 16]); // rest of the def (ugens etc.) is ignored
        b
    }
    #[test] fn parses_controls_in_index_order() {
        let d = parse(&fake()).unwrap();
        assert_eq!(d.name, "bc_perf");
        assert_eq!(d.controls, vec![("out".into(), 0.0), ("amp".into(), 0.2), ("play".into(), 0.0), ("filter".into(), 0.5)]);
    }
    #[test] fn layout_default_and_map() {
        let d = parse(&fake()).unwrap();
        assert_eq!(layout(&d, None), vec![Some(("amp".into(), 0.2)), Some(("filter".into(), 0.5))]);
        assert_eq!(layout(&d, Some("filter - amp nope")), vec![Some(("filter".into(), 0.5)), None, Some(("amp".into(), 0.2)), None]);
    }
}

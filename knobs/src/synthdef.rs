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

/// Controls never put on a knob automatically (buttons, routing).
pub const NOT_KNOBS: [&str; 5] = ["out", "play", "freeze", "gate", "fill"];

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Mode { Toggle, Hold, Trig }

/// Controller button n (1..4) -> control. Map syntax: `b1=play`, `b4=fill:hold`,
/// `b3=t_mutate:trig`; mode defaults to toggle.
#[derive(Clone, PartialEq, Debug)]
pub struct ButtonMap { pub n: usize, pub name: String, pub mode: Mode, pub default: f32 }

/// How a knob's value is shown: plain number, step (REST / TIE / note), scale name.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Hint { Value, Step, Scale }

#[derive(Clone, PartialEq, Debug)]
pub struct KnobMap { pub name: String, pub default: f32, pub hint: Hint }

/// Step decoding from the map's @ lines (the patch's .scd reads the same lines).
#[derive(Clone, PartialEq, Debug)]
pub struct Music { pub root: i32, pub octaves: i32, pub rest: f32, pub tie: f32, pub scales: Vec<(String, Vec<i32>)> }

impl Default for Music {
    fn default() -> Self { Music { root: 48, octaves: 2, rest: 0.03, tie: 0.97, scales: vec![("CHROMA".into(), (0..12).collect())] } }
}

const NOTE_NAMES: [&str; 12] = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

impl Music {
    pub fn scale_index(&self, v: f32) -> usize { ((v * self.scales.len() as f32).floor().max(0.0) as usize).min(self.scales.len() - 1) }
    pub fn scale_name(&self, v: f32) -> &str { &self.scales[self.scale_index(v)].0 }
    /// Same arithmetic as the SynthDef: REST, TIE, or a note name like D#3 (MIDI 60 = C4).
    pub fn step_label(&self, v: f32, scale_v: f32) -> String {
        if v < self.rest { return "REST".into(); }
        if v > self.tie { return "TIE".into(); }
        let sc = &self.scales[self.scale_index(scale_v)].1;
        let n = sc.len() as i32 * self.octaves;
        let d = (((v - self.rest) / (self.tie - self.rest)) * n as f32).floor().clamp(0.0, (n - 1) as f32) as i32;
        let midi = self.root + 12 * (d / sc.len() as i32) + sc[(d % sc.len() as i32) as usize];
        format!("{}{}", NOTE_NAMES[midi.rem_euclid(12) as usize], midi.div_euclid(12) - 1)
    }
}

pub struct Layout { pub knobs: Vec<Option<KnobMap>>, pub buttons: Vec<ButtonMap>, pub music: Music }

pub fn layout(def: &Def, map: Option<&str>) -> Layout {
    let find = |n: &str| def.controls.iter().find(|(c, _)| c == n).cloned();
    let mut knobs = Vec::new();
    let mut buttons = Vec::new();
    let mut music = Music::default();
    let mut scales = Vec::new();
    let text: String = map.unwrap_or("").lines().map(|l| l.split('#').next().unwrap_or("")).collect::<Vec<_>>().join("\n");
    for line in text.lines().filter(|l| l.trim_start().starts_with('@')) {
        let w: Vec<&str> = line.split_whitespace().collect();
        let num = |i: usize| w.get(i).and_then(|v| v.parse::<f32>().ok());
        match w[0] {
            "@root" => if let Some(v) = num(1) { music.root = v as i32 },
            "@octaves" => if let Some(v) = num(1) { music.octaves = (v as i32).max(1) },
            "@rest" => if let Some(v) = num(1) { music.rest = v },
            "@tie" => if let Some(v) = num(1) { music.tie = v },
            "@scale" if w.len() > 2 => {
                let degs: Vec<i32> = w[2..].iter().filter_map(|d| d.parse().ok()).collect();
                if !degs.is_empty() { scales.push((w[1].to_string(), degs)); }
            }
            _ => eprintln!("map: ignoring {line}"),
        }
    }
    if !scales.is_empty() { music.scales = scales; }
    let tokens = text.lines().filter(|l| !l.trim_start().starts_with('@')).flat_map(|l| l.split_whitespace()).collect::<Vec<_>>();
    for t in tokens {
        if let Some((key, rest)) = t.split_once('=') {
            let n = key.trim_start_matches(['b', 'B']).parse::<usize>().ok().filter(|n| (1..=4).contains(n));
            let (name, mode) = rest.split_once(':').unwrap_or((rest, "toggle"));
            let mode = match mode { "hold" => Mode::Hold, "trig" => Mode::Trig, _ => Mode::Toggle };
            match (n, find(name)) {
                (Some(n), Some((name, default))) => buttons.push(ButtonMap { n, name, mode, default }),
                _ => eprintln!("map: ignoring button {t}"),
            }
        } else {
            let (name, hint) = t.split_once(':').unwrap_or((t, ""));
            let hint = match hint { "step" => Hint::Step, "scale" => Hint::Scale, _ => Hint::Value };
            knobs.push(if name == "-" { None } else { find(name).map(|(name, default)| KnobMap { name, default, hint }) });
        }
    }
    if map.is_none() {
        knobs = def.controls.iter().filter(|(n, _)| !NOT_KNOBS.contains(&n.as_str()) && !n.starts_with("t_"))
            .map(|(name, default)| Some(KnobMap { name: name.clone(), default: *default, hint: Hint::Value })).collect();
    }
    if buttons.is_empty() {
        for (n, name) in [(1, "play"), (2, "freeze")] {
            if let Some((name, default)) = find(name) { buttons.push(ButtonMap { n, name, mode: Mode::Toggle, default }); }
        }
    }
    Layout { knobs, buttons, music }
}

pub fn load(dir: &Path, name: &str) -> Result<(Def, Layout), String> {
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
    #[test] fn music_directives_and_step_labels() {
        let def = Def { name: "x".into(), controls: vec![("s1".into(), 0.5), ("scale".into(), 0.25)] };
        let l = layout(&def, Some("# comment\n@root 48\n@scale MAJOR 0 2 4 5 7 9 11\n@scale MINOR 0 2 3 5 7 8 10 # c minor\ns1:step scale:scale"));
        assert_eq!(l.knobs[0].as_ref().unwrap().hint, Hint::Step);
        assert_eq!(l.knobs[1].as_ref().unwrap().hint, Hint::Scale);
        let m = &l.music;
        assert_eq!(m.scale_name(0.25), "MAJOR"); assert_eq!(m.scale_name(0.75), "MINOR"); assert_eq!(m.scale_name(1.0), "MINOR");
        assert_eq!(m.step_label(0.0, 0.75), "REST"); assert_eq!(m.step_label(1.0, 0.75), "TIE");
        // degree 7 of 14 in C minor from C3 = C4; the init value the .scd computes for it
        assert_eq!(m.step_label(0.03 + 7.5 / 14.0 * 0.94, 0.75), "C4");
        assert_eq!(m.step_label(0.03 + 2.5 / 14.0 * 0.94, 0.75), "D#3");
        assert_eq!(m.step_label(0.9699, 0.75), "A#4"); // top degree 13
    }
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
        let km = |n: &str, d: f32| Some(KnobMap { name: n.into(), default: d, hint: Hint::Value });
        let l = layout(&d, None);
        assert_eq!(l.knobs, vec![km("amp", 0.2), km("filter", 0.5)]);
        assert_eq!(l.buttons, vec![ButtonMap { n: 1, name: "play".into(), mode: Mode::Toggle, default: 0.0 }]);
        let l = layout(&d, Some("filter - amp nope\nb2=play:hold b9=amp b3=nope"));
        assert_eq!(l.knobs, vec![km("filter", 0.5), None, km("amp", 0.2), None]);
        assert_eq!(l.buttons, vec![ButtonMap { n: 2, name: "play".into(), mode: Mode::Hold, default: 0.0 }]);
    }
}

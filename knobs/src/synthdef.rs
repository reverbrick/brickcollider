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
pub struct Music { pub root: i32, pub octaves: i32, pub rest: f32, pub tie: f32, pub scales: Vec<Tuning> }

/// A tuning: step offsets in cents within one period, and the period (1200 = octave).
/// No steps = FREE: the knob sweeps pitch continuously over `octaves` octaves.
#[derive(Clone, PartialEq, Debug)]
pub struct Tuning { pub name: String, pub steps: Vec<f32>, pub period: f32 }

impl Default for Music {
    fn default() -> Self { Music { root: 48, octaves: 2, rest: 0.03, tie: 0.97,
        scales: vec![Tuning { name: "CHROMA".into(), steps: (0..12).map(|d| d as f32 * 100.0).collect(), period: 1200.0 }] } }
}

const NOTE_NAMES: [&str; 12] = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

/// `6/5` -> 315.6 cents, `700` -> 700 cents.
fn cents(t: &str) -> Option<f32> {
    match t.split_once('/') {
        Some((a, b)) => { let (a, b) = (a.parse::<f32>().ok()?, b.parse::<f32>().ok()?); (a > 0.0 && b > 0.0).then(|| 1200.0 * (a / b).log2()) }
        None => t.parse().ok(),
    }
}

impl Music {
    pub fn scale_index(&self, v: f32) -> usize { ((v * self.scales.len() as f32).floor().max(0.0) as usize).min(self.scales.len() - 1) }
    pub fn scale_name(&self, v: f32) -> &str { &self.scales[self.scale_index(v)].name }
    /// Cents above the root, the same arithmetic as the SynthDef; None for REST / TIE.
    pub fn step_cents(&self, v: f32, scale_v: f32) -> Option<f32> {
        if v < self.rest || v > self.tie { return None; }
        let t = &self.scales[self.scale_index(scale_v)];
        let norm = (v - self.rest) / (self.tie - self.rest);
        if t.steps.is_empty() { return Some(norm * self.octaves as f32 * 1200.0); }
        let len = t.steps.len() as i32;
        let n = len * self.octaves;
        let d = (norm * n as f32).floor().clamp(0.0, (n - 1) as f32) as i32;
        Some(t.period * (d / len) as f32 + t.steps[(d % len) as usize])
    }
    /// REST, TIE, or the nearest note with its cents offset: C4, E4-14 (MIDI 60 = C4).
    pub fn step_label(&self, v: f32, scale_v: f32) -> String {
        if v < self.rest { return "REST".into(); }
        let Some(c) = self.step_cents(v, scale_v) else { return "TIE".into() };
        let m = self.root as f32 + c / 100.0;
        let n = m.round() as i32;
        let off = ((m - n as f32) * 100.0).round() as i32;
        let name = format!("{}{}", NOTE_NAMES[n.rem_euclid(12) as usize], n.div_euclid(12) - 1);
        if off == 0 { name } else { format!("{name}{off:+}") }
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
                let steps: Vec<f32> = w[2..].iter().filter_map(|d| d.parse::<f32>().ok()).map(|d| d * 100.0).collect();
                if !steps.is_empty() { scales.push(Tuning { name: w[1].to_string(), steps, period: 1200.0 }); }
            }
            // @tuning NAME v1 v2 ... period: ratios (6/5) or cents; the last value repeats
            // the table (2/1 = octave). @tuning NAME alone = FREE, continuous pitch.
            "@tuning" if w.len() > 1 => {
                let mut v: Vec<f32> = w[2..].iter().filter_map(|t| cents(t)).collect();
                let period = if v.len() > 1 { v.pop().unwrap() } else { v.clear(); 1200.0 };
                scales.push(Tuning { name: w[1].to_string(), steps: v, period });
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
            let hint = match hint { "step" => Hint::Step, "scale" | "tuning" => Hint::Scale, _ => Hint::Value };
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
    #[test] fn tunings() {
        let def = Def { name: "x".into(), controls: vec![] };
        let l = layout(&def, Some("@root 60\n@octaves 1\n@tuning JUST 1/1 6/5 3/2 2/1\n@tuning FREE\n@tuning BP 0 146.3 3/1"));
        let m = &l.music;
        assert_eq!(m.scales.len(), 3);
        assert_eq!(m.scale_name(0.0), "JUST"); assert_eq!(m.scale_name(0.5), "FREE"); assert_eq!(m.scale_name(0.9), "BP");
        let at = |d: f32, n: f32| 0.03 + (d + 0.5) / n * 0.94;
        assert_eq!(m.step_label(at(0.0, 3.0), 0.0), "C4");
        assert_eq!(m.step_label(at(1.0, 3.0), 0.0), "D#4+16");   // 6/5 = 315.6 cents
        assert_eq!(m.step_label(at(2.0, 3.0), 0.0), "G4+2");     // 3/2 = 702 cents
        assert_eq!(m.step_label(0.5, 0.5), "F#4");               // FREE: halfway up one octave
        assert!((m.scales[2].period - 1902.0).abs() < 0.1);
        assert_eq!(m.step_label(0.99, 0.0), "TIE");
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

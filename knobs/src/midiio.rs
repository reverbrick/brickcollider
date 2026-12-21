//! MIDI devices besides the knob controller: everything in /dev/snd/midiC*D0 that is
//! not the controller gets MIDI clock and notes out, and any device can send clock in.
//! The controller is the card whose ALSA id (/proc/asound/cardN/id) matches
//! `--controller` (default `picope`), else the first device that isn't the
//! Temps Utile bridge (tu-bridge/), which is never a controller.
use std::fs::File;
use std::io::Write;

/// (device path, ALSA card id), sorted by path.
pub fn devices() -> Vec<(String, String)> {
    let Ok(rd) = std::fs::read_dir("/dev/snd") else { return Vec::new() };
    let mut v: Vec<(String, String)> = rd.filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|n| n.starts_with("midiC") && n.ends_with("D0"))
        .map(|n| {
            let card = n.trim_start_matches("midiC").trim_end_matches("D0").to_string();
            let id = std::fs::read_to_string(format!("/proc/asound/card{card}/id")).unwrap_or_default().trim().to_string();
            (format!("/dev/snd/{n}"), id)
        }).collect();
    v.sort();
    v
}

/// ALSA card id of the Temps Utile running tu-bridge (its USB product name).
pub const BRIDGE_ID: &str = "BrickBridge";

/// The controller's path among `devs`: `fixed`, else the card named `want`, else the
/// first that isn't the bridge.
pub fn controller(devs: &[(String, String)], fixed: Option<&str>, want: &str) -> Option<String> {
    if let Some(f) = fixed { return Some(f.to_string()); }
    devs.iter().find(|(_, id)| id == want)
        .or_else(|| devs.iter().find(|(_, id)| id != BRIDGE_ID))
        .map(|(p, _)| p.clone())
}

/// Open outputs: every device except the controller.
#[derive(Default)]
pub struct Outs { files: Vec<(String, File)> }

impl Outs {
    pub fn refresh(&mut self, devs: &[(String, String)], ctrl: Option<&str>) {
        self.files.retain(|(p, _)| devs.iter().any(|(d, _)| d == p));
        for (p, _) in devs {
            if Some(p.as_str()) == ctrl || self.files.iter().any(|(q, _)| q == p) { continue; }
            match std::fs::OpenOptions::new().write(true).open(p) {
                Ok(f) => { println!("MIDI out {p}"); self.files.push((p.clone(), f)); }
                Err(e) => eprintln!("MIDI out {p}: {e}"),
            }
        }
    }
    pub fn send(&mut self, bytes: &[u8]) {
        self.files.retain_mut(|(p, f)| match f.write_all(bytes) { Ok(()) => true, Err(e) => { eprintln!("MIDI out {p}: {e}"); false } });
    }
    pub fn any(&self) -> bool { !self.files.is_empty() }
}

pub const CLOCK: u8 = 0xF8;
pub const START: u8 = 0xFA;
pub const CONTINUE: u8 = 0xFB;
pub const STOP: u8 = 0xFC;

pub fn note_on(ch: u8, note: u8, vel: u8) -> [u8; 3] { [0x90 | (ch & 15), note & 127, vel.clamp(1, 127)] }
pub fn note_off(ch: u8, note: u8) -> [u8; 3] { [0x80 | (ch & 15), note & 127, 0] }
/// Pitch bend for an offset in semitones (receiver's bend range +-2 semitones).
pub fn bend(ch: u8, semis: f32) -> [u8; 3] {
    let v = (8192.0 + semis / 2.0 * 8192.0).round().clamp(0.0, 16383.0) as u16;
    [0xE0 | (ch & 15), (v & 127) as u8, (v >> 7) as u8]
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn messages() {
        assert_eq!(note_on(9, 36, 100), [0x99, 36, 100]);
        assert_eq!(note_off(0, 60), [0x80, 60, 0]);
        assert_eq!(bend(1, 0.0), [0xE1, 0, 64]);   // centre = 8192
        assert_eq!(bend(0, 2.0), [0xE0, 127, 127]);
        let devs = vec![("/dev/snd/midiC1D0".to_string(), "picope".to_string()), ("/dev/snd/midiC2D0".to_string(), "UM1".to_string())];
        assert_eq!(controller(&devs, None, "picope").as_deref(), Some("/dev/snd/midiC1D0"));
        assert_eq!(controller(&devs, None, "other").as_deref(), Some("/dev/snd/midiC1D0"));
        assert_eq!(controller(&devs[1..], None, "picope").as_deref(), Some("/dev/snd/midiC2D0"));
        // the bridge is never the controller, even when it's the only device
        let bridge = vec![("/dev/snd/midiC1D0".to_string(), BRIDGE_ID.to_string()), ("/dev/snd/midiC2D0".to_string(), "picope".to_string())];
        assert_eq!(controller(&bridge, None, "picope").as_deref(), Some("/dev/snd/midiC2D0"));
        assert_eq!(controller(&bridge, None, "other").as_deref(), Some("/dev/snd/midiC2D0"));
        assert_eq!(controller(&bridge[..1], None, "picope"), None);
    }
}

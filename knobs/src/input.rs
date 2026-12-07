//! Gamepad buttons from evdev (struct input_event: 16-byte timeval, u16 type,
//! u16 code, i32 value on aarch64). Calls `f(code, value)` for EV_KEY events.
use std::io::Read;

pub const BTN_B: u16 = 304; // BTN_SOUTH
pub const BTN_A: u16 = 305; // BTN_EAST
pub const BTN_X: u16 = 307; // BTN_NORTH
pub const BTN_Y: u16 = 308; // BTN_WEST
pub const BTN_L1: u16 = 310;
pub const BTN_R1: u16 = 311;
pub const BTN_SELECT: u16 = 314;
pub const BTN_START: u16 = 315;
pub const KEY_VOLUMEDOWN: u16 = 114;
pub const KEY_VOLUMEUP: u16 = 115;

/// /dev/input/eventN of the device with this name in /proc/bus/input/devices.
pub fn find(name: &str) -> Option<String> {
    let devs = std::fs::read_to_string("/proc/bus/input/devices").ok()?;
    for block in devs.split("\n\n") {
        if block.contains(&format!("Name=\"{name}\"")) {
            let h = block.lines().find(|l| l.starts_with("H: Handlers="))?;
            let ev = h.split_whitespace().find(|t| t.starts_with("event"))?;
            return Some(format!("/dev/input/{ev}"));
        }
    }
    None
}

pub fn run(path: &str, mut f: impl FnMut(u16, i32)) -> std::io::Result<()> {
    let mut dev = std::fs::File::open(path)?;
    let mut ev = [0u8; 24];
    loop {
        dev.read_exact(&mut ev)?;
        let typ = u16::from_ne_bytes([ev[16], ev[17]]);
        let code = u16::from_ne_bytes([ev[18], ev[19]]);
        let value = i32::from_ne_bytes([ev[20], ev[21], ev[22], ev[23]]);
        if typ == 1 { f(code, value); }
    }
}

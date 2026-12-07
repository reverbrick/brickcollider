//! Gamepad buttons from evdev (struct input_event: 16-byte timeval, u16 type,
//! u16 code, i32 value on aarch64). Calls `f(code, value)` for EV_KEY events and for
//! the d-pad (as DPAD_* codes).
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
// The d-pad arrives as hat axes (EV_ABS ABS_HAT0X/Y, -1/0/1); `run` turns them into
// these key codes (press 1, release 0).
pub const DPAD_UP: u16 = 544;
pub const DPAD_DOWN: u16 = 545;
pub const DPAD_LEFT: u16 = 546;
pub const DPAD_RIGHT: u16 = 547;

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
    let mut hat = [0i32; 2]; // x, y
    loop {
        dev.read_exact(&mut ev)?;
        let typ = u16::from_ne_bytes([ev[16], ev[17]]);
        let code = u16::from_ne_bytes([ev[18], ev[19]]);
        let value = i32::from_ne_bytes([ev[20], ev[21], ev[22], ev[23]]);
        if typ == 1 { f(code, value); }
        if typ == 3 && (code == 16 || code == 17) {
            let a = (code - 16) as usize;
            let key = |v: i32| match (a, v < 0) { (0, true) => DPAD_LEFT, (0, false) => DPAD_RIGHT, (_, true) => DPAD_UP, (_, false) => DPAD_DOWN };
            let v = value.signum();
            if v == hat[a] { continue; }
            if hat[a] != 0 { f(key(hat[a]), 0); }
            if v != 0 { f(key(v), 1); }
            hat[a] = v;
        }
    }
}

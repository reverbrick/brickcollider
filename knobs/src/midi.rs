//! MIDI byte stream -> (cc, 14-bit value). MSB on CC n (0..31), LSB on CC n+32.
//! Handles running status, realtime bytes, and an MSB that arrives without its
//! LSB (emitted with the last LSB for that CC once the next message shows up).
pub struct Midi14 {
    status: u8,
    data: Vec<u8>,
    msb: [u8; 32],
    lsb: [u8; 32],
    pending: Option<u8>,
}

impl Midi14 {
    pub fn new() -> Self {
        Midi14 { status: 0, data: Vec::with_capacity(2), msb: [0; 32], lsb: [0; 32], pending: None }
    }

    pub fn feed(&mut self, b: u8, out: &mut Vec<(u8, u16)>) {
        if b >= 0xF8 { return; }
        if b & 0x80 != 0 { self.status = b; self.data.clear(); return; }
        if self.status & 0xF0 != 0xB0 { return; }
        self.data.push(b);
        if self.data.len() < 2 { return; }
        let (cc, val) = (self.data[0], self.data[1]);
        self.data.clear();
        match cc {
            0..=31 => {
                if let Some(p) = self.pending.take() { out.push((p, self.value(p))); }
                self.msb[cc as usize] = val;
                self.pending = Some(cc);
            }
            32..=63 => {
                let c = cc - 32;
                self.lsb[c as usize] = val;
                if self.pending == Some(c) { self.pending = None; }
                out.push((c, self.value(c)));
            }
            _ => {}
        }
    }

    fn value(&self, cc: u8) -> u16 { (self.msb[cc as usize] as u16) << 7 | self.lsb[cc as usize] as u16 }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn run(bytes: &[u8]) -> Vec<(u8, u16)> { let mut p = Midi14::new(); let mut o = Vec::new(); for &b in bytes { p.feed(b, &mut o); } o }
    #[test] fn pairs_msb_lsb() { assert_eq!(run(&[0xB0, 0x0F, 0x4C, 0xB0, 0x2F, 0x65]), vec![(15, 0x4C << 7 | 0x65)]); }
    #[test] fn running_status() { assert_eq!(run(&[0xB0, 0x03, 0x01, 0x23, 0x02]), vec![(3, 1 << 7 | 2)]); }
    #[test] fn msb_without_lsb_reuses_last_lsb() {
        assert_eq!(run(&[0xB0, 0x03, 0x00, 0xB0, 0x02, 0x00, 0xB0, 0x22, 0x05]), vec![(3, 0), (2, 5)]);
    }
    #[test] fn ignores_non_cc_and_realtime() { assert_eq!(run(&[0x90, 0x40, 0x7F, 0xF8, 0xB0, 0x00, 0x7F, 0xF8, 0x20, 0x7F]), vec![(0, 16383)]); }
}

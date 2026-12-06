//! MIDI byte stream -> knob and button events (OpenDeck pico_pe, channel 1).
//! Knobs: 14-bit, MSB on CC n (0..31) immediately followed by LSB on CC n+32.
//! Buttons: a lone MSB (CC 0..3, 127 = pressed, 0 = released) with no LSB.
//! Knobs 13-16 use the same CC numbers as the buttons, so a pending MSB is only
//! a knob once its LSB arrives; otherwise it is a button: when the next message
//! is not its LSB, or when the stream goes quiet (`flush`).
#[derive(Debug, PartialEq)]
pub enum Ev { Knob(u8, u16), Button(u8, bool) }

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

    pub fn has_pending(&self) -> bool { self.pending.is_some() }

    /// The stream went quiet with an MSB still waiting: it was a button.
    pub fn flush(&mut self, out: &mut Vec<Ev>) {
        if let Some(p) = self.pending.take() { out.push(Ev::Button(p, self.msb[p as usize] >= 64)); }
    }

    pub fn feed(&mut self, b: u8, out: &mut Vec<Ev>) {
        if b >= 0xF8 { return; }
        if b & 0x80 != 0 { self.status = b; self.data.clear(); return; }
        if self.status & 0xF0 != 0xB0 { return; }
        self.data.push(b);
        if self.data.len() < 2 { return; }
        let (cc, val) = (self.data[0], self.data[1]);
        self.data.clear();
        match cc {
            0..=31 => {
                self.flush(out);
                self.msb[cc as usize] = val;
                self.pending = Some(cc);
            }
            32..=63 => {
                let c = cc - 32;
                if self.pending.is_some() && self.pending != Some(c) { self.flush(out); }
                self.pending = None;
                self.lsb[c as usize] = val;
                out.push(Ev::Knob(c, (self.msb[c as usize] as u16) << 7 | val as u16));
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Ev::*;
    fn run(bytes: &[u8]) -> Vec<Ev> { let mut p = Midi14::new(); let mut o = Vec::new(); for &b in bytes { p.feed(b, &mut o); } p.flush(&mut o); o }
    #[test] fn pairs_msb_lsb() { assert_eq!(run(&[0xB0, 0x0F, 0x4C, 0xB0, 0x2F, 0x65]), vec![Knob(15, 0x4C << 7 | 0x65)]); }
    #[test] fn running_status() { assert_eq!(run(&[0xB0, 0x03, 0x01, 0x23, 0x02]), vec![Knob(3, 1 << 7 | 2)]); }
    #[test] fn ignores_non_cc_and_realtime() { assert_eq!(run(&[0x90, 0x40, 0x7F, 0xF8, 0xB0, 0x00, 0x7F, 0xF8, 0x20, 0x7F]), vec![Knob(0, 16383)]); }
    // captured from the controller: buttons 1..4 pressed and released in turn
    #[test] fn lone_msbs_are_buttons() {
        assert_eq!(run(&[0xB0, 0, 0x7F, 0xB0, 0, 0, 0xB0, 1, 0x7F, 0xB0, 1, 0]),
            vec![Button(0, true), Button(0, false), Button(1, true), Button(1, false)]);
    }
    #[test] fn button_then_knob_on_same_cc() {
        assert_eq!(run(&[0xB0, 3, 0x7F, 0xB0, 3, 0x10, 0xB0, 0x23, 0x05]), vec![Button(3, true), Knob(3, 0x10 << 7 | 5)]);
    }
}

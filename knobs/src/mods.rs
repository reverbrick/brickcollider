//! Modulators for the MOD page: slow sources bcknobs adds to any parameter of the
//! running patch, so it works for every patch without changing its SynthDef.
//! Output is -1..1; the MOD page's DEPTH (-1..+1) scales it to +-0.5 of the knob range.

pub const SHAPES: [&str; 6] = ["SINE", "TRI", "RAMP", "SQR", "SH", "DRIFT"];

pub struct Mod { phase: f64, a: f32, b: f32, rng: u32 }

impl Mod {
    pub fn new(seed: u32) -> Self {
        let mut m = Mod { phase: 0.0, a: 0.0, b: 0.0, rng: seed.max(1) };
        m.a = m.rand(); m.b = m.rand();
        m
    }
    fn rand(&mut self) -> f32 { // xorshift32 -> -1..1
        self.rng ^= self.rng << 13; self.rng ^= self.rng >> 17; self.rng ^= self.rng << 5;
        (self.rng as f32 / u32::MAX as f32) * 2.0 - 1.0
    }
    /// Advance `dt` seconds at `hz`; the value for `shape` (index into SHAPES).
    pub fn tick(&mut self, shape: usize, hz: f32, dt: f32) -> f32 {
        self.phase += (hz * dt) as f64;
        if self.phase >= 1.0 { self.phase = self.phase.fract(); self.a = self.b; self.b = self.rand(); }
        let p = self.phase as f32;
        match shape {
            0 => (p * std::f32::consts::TAU).sin(),
            1 => 1.0 - 4.0 * (p - 0.5).abs(),
            2 => 2.0 * p - 1.0,
            3 => if p < 0.5 { 1.0 } else { -1.0 },
            4 => self.b,                                                        // sample & hold
            _ => self.a + (self.b - self.a) * (1.0 - (p * std::f32::consts::PI).cos()) / 2.0, // drift
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn shapes_stay_in_range() {
        let mut m = Mod::new(7);
        for shape in 0..SHAPES.len() {
            for _ in 0..1000 { let v = m.tick(shape, 3.0, 0.01); assert!((-1.0..=1.0).contains(&v), "{shape}: {v}"); }
        }
        let mut s = Mod::new(1);
        assert!(s.tick(0, 0.25, 1.0) > 0.99); // a quarter of a sine cycle
    }
}

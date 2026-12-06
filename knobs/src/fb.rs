//! Linux framebuffer drawing: an in-memory frame, flushed (dirty rows only) to
//! the page /dev/fb0 is currently panned to. 32 bpp, 0xAARRGGBB.
use crate::font;
use std::fs::{File, OpenOptions};
use std::os::unix::fs::FileExt;

pub struct Fb { file: File, pub w: usize, pub h: usize, stride: usize, px: Vec<u32>, dirty: Option<(usize, usize)> }

fn sysfs(name: &str) -> String { std::fs::read_to_string(format!("/sys/class/graphics/fb0/{name}")).unwrap_or_default() }

impl Fb {
    pub fn open() -> std::io::Result<Fb> {
        let file = OpenOptions::new().read(true).write(true).open("/dev/fb0")?;
        // modes: "U:1024x768p-60"
        let mode = sysfs("modes");
        let dims = (|| {
            let (w, rest) = mode.lines().next()?.split(':').nth(1)?.split_once('x')?;
            let h: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
            Some((w.parse().ok()?, h.parse().ok()?))
        })();
        let (w, h) = dims.unwrap_or((1024, 768));
        let stride = sysfs("stride").trim().parse().unwrap_or(w * 4);
        if sysfs("bits_per_pixel").trim() != "32" { eprintln!("warning: framebuffer is not 32 bpp"); }
        Ok(Fb { file, w, h, stride, px: vec![0xFF000000; w * h], dirty: Some((0, h)) })
    }

    fn mark(&mut self, y0: usize, y1: usize) {
        self.dirty = Some(match self.dirty { Some((a, b)) => (a.min(y0), b.max(y1)), None => (y0, y1) });
    }

    pub fn rect(&mut self, x: usize, y: usize, w: usize, h: usize, c: u32) {
        let (x1, y1) = ((x + w).min(self.w), (y + h).min(self.h));
        if x >= x1 || y >= y1 { return; }
        for row in y..y1 { self.px[row * self.w + x..row * self.w + x1].fill(c); }
        self.mark(y, y1);
    }

    /// Draw text; returns the width used. Advance is 6*scale per character.
    pub fn text(&mut self, x: usize, y: usize, scale: usize, c: u32, s: &str) -> usize {
        for (i, ch) in s.chars().enumerate() {
            let g = font::glyph(ch);
            let gx = x + i * (font::W + 1) * scale;
            for (r, bits) in g.iter().enumerate() {
                for col in 0..font::W {
                    if bits >> (font::W - 1 - col) & 1 == 1 { self.rect(gx + col * scale, y + r * scale, scale, scale, c); }
                }
            }
        }
        s.chars().count() * (font::W + 1) * scale
    }

    pub fn flush(&mut self) {
        let Some((y0, y1)) = self.dirty.take() else { return };
        let pan_y: usize = sysfs("pan").trim().split(',').nth(1).and_then(|v| v.parse().ok()).unwrap_or(0);
        let bytes = |rows: &[u32]| unsafe { std::slice::from_raw_parts(rows.as_ptr() as *const u8, rows.len() * 4) };
        if self.stride == self.w * 4 {
            let _ = self.file.write_all_at(bytes(&self.px[y0 * self.w..y1 * self.w]), ((pan_y + y0) * self.stride) as u64);
        } else {
            for row in y0..y1 {
                let _ = self.file.write_all_at(bytes(&self.px[row * self.w..(row + 1) * self.w]), ((pan_y + row) * self.stride) as u64);
            }
        }
    }
}

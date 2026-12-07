//! Linux framebuffer drawing: an in-memory frame, flushed (dirty rectangles only) to
//! the page /dev/fb0 is currently panned to. 32 bpp, 0xAARRGGBB.
//! Writes to /dev/fb0 compete with the audio threads for memory bandwidth on the
//! Brick (a full 3 MB frame at 30 fps causes xruns), so flushes write only what
//! changed and pause briefly between large chunks.
use crate::font;
use std::fs::{File, OpenOptions};
use std::os::unix::fs::FileExt;

pub struct Fb { file: File, pub w: usize, pub h: usize, stride: usize, px: Vec<u32>, dirty: Vec<(usize, usize, usize, usize)> }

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
        Ok(Fb { file, w, h, stride, px: vec![0xFF000000; w * h], dirty: vec![(0, 0, w, h)] })
    }

    /// Add a dirty rectangle (x0, y0, x1, y1), merged with one it touches.
    fn mark(&mut self, x0: usize, y0: usize, x1: usize, y1: usize) {
        let touches = |r: &(usize, usize, usize, usize)| x0 <= r.2 && r.0 <= x1 && y0 <= r.3 && r.1 <= y1;
        if let Some(r) = self.dirty.iter_mut().find(|r| touches(r)) {
            *r = (r.0.min(x0), r.1.min(y0), r.2.max(x1), r.3.max(y1));
        } else if self.dirty.len() >= 24 {
            let r = &mut self.dirty[0];
            *r = (r.0.min(x0), r.1.min(y0), r.2.max(x1), r.3.max(y1));
        } else {
            self.dirty.push((x0, y0, x1, y1));
        }
    }

    pub fn rect(&mut self, x: usize, y: usize, w: usize, h: usize, c: u32) {
        let (x1, y1) = ((x + w).min(self.w), (y + h).min(self.h));
        if x >= x1 || y >= y1 { return; }
        for row in y..y1 { self.px[row * self.w + x..row * self.w + x1].fill(c); }
        self.mark(x, y, x1, y1);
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
        if self.dirty.is_empty() { return; }
        let pan_y: usize = sysfs("pan").trim().split(',').nth(1).and_then(|v| v.parse().ok()).unwrap_or(0);
        let bytes = |rows: &[u32]| unsafe { std::slice::from_raw_parts(rows.as_ptr() as *const u8, rows.len() * 4) };
        let mut since_pause = 0usize;
        for (x0, y0, x1, y1) in std::mem::take(&mut self.dirty) {
            for row in y0..y1 {
                let seg = &self.px[row * self.w + x0..row * self.w + x1];
                let _ = self.file.write_all_at(bytes(seg), ((pan_y + row) * self.stride + x0 * 4) as u64);
                since_pause += seg.len() * 4;
                if since_pause >= 128 * 1024 { std::thread::sleep(std::time::Duration::from_millis(1)); since_pause = 0; }
            }
        }
    }
}

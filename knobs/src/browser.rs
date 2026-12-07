//! A scrolling list with a detail panel beside it: the PATCHES screen, and later any
//! file list (samples, recordings). The caller owns the items and draws the panel;
//! this keeps the selection, the scroll position and which rows need drawing.
//!
//! Rows are drawn a few per frame like the knob cells (big framebuffer writes starve
//! the audio threads, see fb.rs), and the list scrolls by whole pages so a move
//! normally redraws two rows.
use crate::fb::Fb;

pub const ROW_H: usize = 60;
pub const LIST_W: usize = 600;

const BG: u32 = 0xFF0E1013;
const ROW_SEL: u32 = 0xFF1C2025;
const DIM: u32 = 0xFF4A525A;
const NAME: u32 = 0xFFA8B2BC;
const VALUE: u32 = 0xFFFFFFFF;
const TRACK: u32 = 0xFF1C2025;
const THUMB: u32 = 0xFF4A525A;
const CYAN: u32 = 0xFF40C8F0;

/// One line: its text, a dim note on the right, and an optional coloured tag
/// (PLAYING, say) shown instead of the note.
#[derive(Clone, Debug, PartialEq)]
pub struct Item { pub label: String, pub note: String, pub tag: Option<(String, u32)> }

pub struct List {
    pub items: Vec<Item>,
    pub sel: usize,
    top: usize,
    rows: usize,
    dirty: Vec<bool>,      // per visible row
    pub panel_dirty: bool, // the selection changed: redraw the panel
}

impl List {
    /// `height`: pixels available for rows.
    pub fn new(items: Vec<Item>, sel: usize, height: usize) -> List {
        let rows = (height / ROW_H).max(1);
        let sel = sel.min(items.len().saturating_sub(1));
        List { top: sel / rows * rows, items, sel, rows, dirty: vec![true; rows], panel_dirty: true }
    }
    #[cfg(test)] pub fn rows(&self) -> usize { self.rows }
    pub fn len(&self) -> usize { self.items.len() }
    #[allow(dead_code)] // for file lists
    pub fn selected(&self) -> Option<&Item> { self.items.get(self.sel) }

    /// Select item i (clamped); returns whether the selection changed.
    pub fn select(&mut self, i: usize) -> bool {
        let i = i.min(self.items.len().saturating_sub(1));
        if i == self.sel || self.items.is_empty() { return false; }
        let top = i / self.rows * self.rows;
        if top != self.top { self.top = top; self.dirty.fill(true); }
        else { self.mark(self.sel); self.mark(i); }
        self.sel = i;
        self.panel_dirty = true;
        true
    }
    /// Move by d items, stopping at the ends.
    pub fn step(&mut self, d: isize) -> bool { self.select((self.sel as isize + d).max(0) as usize) }
    /// Move by d pages.
    pub fn page(&mut self, d: isize) -> bool { self.step(d * self.rows as isize) }
    /// Select by a knob position 0..1 over the whole list.
    pub fn scrub(&mut self, pos: f32) -> bool { self.select((pos.clamp(0.0, 1.0) * self.len().saturating_sub(1) as f32).round() as usize) }

    /// Replace one item's text (redrawn if visible).
    pub fn set_item(&mut self, i: usize, item: Item) {
        if self.items.get(i).is_some_and(|x| *x != item) { self.items[i] = item; self.mark(i); }
    }
    pub fn redraw(&mut self) { self.dirty.fill(true); self.panel_dirty = true; }
    pub fn needs_rows(&self) -> bool { self.dirty.contains(&true) }

    fn mark(&mut self, i: usize) { if i >= self.top && i < self.top + self.rows { self.dirty[i - self.top] = true; } }

    /// Draw up to `max` dirty rows in the column x..x+w from y0 down.
    pub fn draw_rows(&mut self, fb: &mut Fb, x: usize, y0: usize, w: usize, max: usize) {
        let todo: Vec<usize> = (0..self.rows).filter(|&r| self.dirty[r]).take(max).collect();
        for r in todo { self.draw_row(fb, r, x, y0, w); self.dirty[r] = false; }
    }

    fn draw_row(&self, fb: &mut Fb, r: usize, x: usize, y0: usize, w: usize) {
        let y = y0 + r * ROW_H;
        let i = self.top + r;
        let bar_x = x + w - 10;
        fb.rect(x, y, w - 10, ROW_H, BG);
        if let Some(it) = self.items.get(i) {
            let sel = i == self.sel;
            if sel {
                fb.rect(x + 8, y + 4, w - 34, ROW_H - 8, ROW_SEL);
                fb.rect(x + 8, y + 4, 6, ROW_H - 8, CYAN);
            }
            fb.text(x + 26, y + 23, 2, DIM, &format!("{:02}", i + 1));
            let (tag, col) = it.tag.clone().unwrap_or((it.note.clone(), DIM));
            let tw = tag.chars().count() * 12;
            let room = w.saturating_sub(34 + 68 + tw + 24) / 18;
            let label: String = it.label.chars().take(room).collect();
            fb.text(x + 68, y + 19, 3, if sel { VALUE } else { NAME }, &label);
            if tw > 0 { fb.text(x + w - 34 - tw - 6, y + 23, 2, col, &tag); }
        }
        // scrollbar: this row's piece of the track and thumb
        fb.rect(bar_x, y, 6, ROW_H, TRACK);
        let total = (self.rows * ROW_H) as f32;
        if self.items.len() > self.rows {
            let n = self.items.len() as f32;
            let (t0, t1) = (self.top as f32 / n * total, ((self.top + self.rows) as f32 / n).min(1.0) * total);
            let (r0, r1) = ((r * ROW_H) as f32, ((r + 1) * ROW_H) as f32);
            let (a, b) = (t0.max(r0), t1.min(r1));
            if b > a { fb.rect(bar_x, y0 + a as usize, 6, (b - a).ceil() as usize, THUMB); }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn items(n: usize) -> Vec<Item> { (0..n).map(|i| Item { label: format!("p{i}"), note: String::new(), tag: None }).collect() }
    #[test] fn paging() {
        let mut l = List::new(items(30), 13, 12 * ROW_H);
        assert_eq!((l.rows(), l.top), (12, 12));
        l.dirty.fill(false);
        assert!(l.step(1));
        assert_eq!(l.dirty.iter().filter(|&&d| d).count(), 2); // same page: two rows
        assert!(l.page(1));
        assert_eq!((l.sel, l.top), (26, 24));
        assert!(l.needs_rows());
        assert!(l.step(10) && l.sel == 29);
        assert!(!l.step(1)); // stays at the end
        assert!(l.scrub(0.0) && l.sel == 0 && l.top == 0);
        let mut e = List::new(vec![], 3, 600);
        assert!(!e.step(1) && e.selected().is_none());
    }
}

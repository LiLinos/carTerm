//! What a device does with a terminal, in the bytes that its program is to get.
use crate::core::{Core, Handle};
use std::ffi::{c_int, c_void};
use std::ptr::{null, null_mut};

unsafe extern "C" {
    fn ghostty_key_event_new(a: *const c_void, e: *mut Handle) -> c_int;
    fn ghostty_key_event_free(e: Handle);
    fn ghostty_key_event_set_action(e: Handle, action: c_int) -> c_int;
    fn ghostty_key_event_set_key(e: Handle, key: c_int) -> c_int;
    fn ghostty_key_event_set_mods(e: Handle, mods: u16) -> c_int;
    fn ghostty_key_event_set_consumed_mods(e: Handle, mods: u16) -> c_int;
    fn ghostty_key_event_set_utf8(e: Handle, t: Text) -> c_int;
    fn ghostty_key_event_set_unshifted_codepoint(e: Handle, c: u32) -> c_int;
    fn ghostty_key_encoder_new(a: *const c_void, e: *mut Handle) -> c_int;
    fn ghostty_key_encoder_free(e: Handle);
    fn ghostty_key_encoder_set_from_terminal(e: Handle, t: Handle) -> c_int;
    fn ghostty_key_encoder_encode(e: Handle, event: Handle, p: *mut u8, n: usize, out: *mut usize) -> c_int;
    fn ghostty_mouse_event_new(a: *const c_void, e: *mut Handle) -> c_int;
    fn ghostty_mouse_event_free(e: Handle);
    fn ghostty_mouse_event_set_action(e: Handle, action: c_int) -> c_int;
    fn ghostty_mouse_event_set_button(e: Handle, button: c_int) -> c_int;
    fn ghostty_mouse_event_set_position(e: Handle, p: Position) -> c_int;
    fn ghostty_mouse_encoder_new(a: *const c_void, e: *mut Handle) -> c_int;
    fn ghostty_mouse_encoder_free(e: Handle);
    fn ghostty_mouse_encoder_set(e: Handle, option: c_int, value: *const c_void) -> c_int;
    fn ghostty_mouse_encoder_set_from_terminal(e: Handle, t: Handle) -> c_int;
    fn ghostty_mouse_encoder_encode(e: Handle, event: Handle, p: *mut u8, n: usize, out: *mut usize) -> c_int;
    fn ghostty_paste_encode(p: *mut u8, n: usize, bracketed: bool, out: *mut u8, room: usize, written: *mut usize) -> c_int;
}
#[repr(C)]
struct Text(*const u8, usize);
#[repr(C)]
#[derive(Clone, Copy)]
struct Position(f32, f32);
#[repr(C)]
struct Screen {
    size: usize,
    /// Of the screen, of a cell; the edges.
    pixels: [u32; 8],
}

const SHIFT: u16 = 1;
const CONTROL: u16 = 2;
const ALT: u16 = 4;

/// A key by its name, as the page says it (`TerminalKey` in the app); None: there is none.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Key {
    /// Its number in the library, what it types by itself, and what is held down.
    Named(c_int, Option<char>, u16),
    /// ESC and then this.
    Meta(char),
}

impl Key {
    pub fn named(name: &str) -> Option<Key> {
        if let Some(c) = name.strip_prefix("alt+").filter(|c| c.len() == 1).and_then(|c| c.chars().next()).filter(|c| *c > ' ') {
            return Some(Key::Meta(c));
        }
        let name = name.to_lowercase();
        let mut parts: Vec<&str> = name.split('+').collect();
        let last = parts.pop()?;
        let mods = parts.iter().try_fold(0, |m, p| match *p {
            "ctrl" | "control" => Some(m | CONTROL),
            "shift" => Some(m | SHIFT),
            "alt" => Some(m | ALT),
            _ => None,
        })?;
        const NAMES: [(&str, c_int); 32] = [
            ("enter", 58), ("return", 58), ("escape", 120), ("esc", 120), ("tab", 64), ("space", 63), ("backspace", 53), ("delete", 68), ("up", 78), ("down", 75),
            ("left", 76), ("right", 77), ("home", 71), ("end", 69), ("pageup", 74), ("pagedown", 73), ("insert", 72), ("f1", 121), ("f2", 122), ("f3", 123), ("f4", 124),
            ("f5", 125), ("f6", 126), ("f7", 127), ("f8", 128), ("f9", 129), ("f10", 130), ("[", 3), ("]", 4), ("\\", 2), ("/", 50), ("", 0),
        ];
        let mut letters = last.chars();
        let one = letters.next().filter(|_| letters.next().is_none());
        let code = match one {
            Some(c @ 'a'..='z') => 20 + (c as c_int - 'a' as c_int),
            _ => NAMES.iter().find(|(n, _)| *n == last && !n.is_empty())?.1,
        };
        // A letter alone is text.
        if one.is_some() && mods != CONTROL {
            return None;
        }
        Some(Key::Named(code, if last == "space" { Some(' ') } else { one }, mods))
    }
}

impl Core {
    pub fn key(&mut self, k: Key) -> Vec<u8> {
        let (code, types, mods) = match k {
            Key::Meta(c) => return format!("\x1b{c}").into_bytes(),
            // The library has no control characters for signs.
            Key::Named(_, Some(c @ ('[' | '\\' | ']' | '/')), CONTROL) if !self.wants_kitty_keys() => return vec![if c == '/' { 0x1f } else { c as u8 & 0x1f }],
            Key::Named(a, b, c) => (a, b, c),
        };
        let mut b = [0u8; 128];
        // SAFETY: all of it lives until the end of this block.
        unsafe {
            let (mut e, mut enc, mut n) = (null_mut(), null_mut(), 0);
            assert_eq!((ghostty_key_event_new(null(), &mut e), ghostty_key_encoder_new(null(), &mut enc)), (0, 0));
            ghostty_key_event_set_action(e, 1);
            ghostty_key_event_set_key(e, code);
            ghostty_key_event_set_mods(e, mods);
            let mut t = [0u8; 4];
            if let Some(c) = types {
                let s = c.encode_utf8(&mut t);
                ghostty_key_event_set_utf8(e, Text(s.as_ptr(), s.len()));
                ghostty_key_event_set_unshifted_codepoint(e, c as u32);
                ghostty_key_event_set_consumed_mods(e, mods & SHIFT);
            }
            ghostty_key_encoder_set_from_terminal(enc, self.t);
            let r = ghostty_key_encoder_encode(enc, e, b.as_mut_ptr(), b.len(), &mut n);
            ghostty_key_event_free(e);
            ghostty_key_encoder_free(enc);
            if r == 0 { b[..n].to_vec() } else { vec![] }
        }
    }

    /// The wheel over a cell, by so many lines, up when positive.
    pub fn wheel(&mut self, lines: i64, x: i64, y: i64) -> Vec<u8> {
        let n = lines.unsigned_abs().min(200) as usize;
        if self.wants_mouse() {
            return self.mouse(0, if lines > 0 { 4 } else { 5 }, x, y).repeat(n);
        }
        // Programs without a mouse get it as arrow keys (`mouse-alternate-scroll`).
        if self.other_screen() && self.mode(1007) { self.key(Key::Named(if lines > 0 { 78 } else { 75 }, None, 0)).repeat(n) } else { vec![] }
    }
    pub fn click(&mut self, x: i64, y: i64) -> Vec<u8> {
        if !self.wants_mouse() {
            return vec![];
        }
        [self.mouse(0, 1, x, y), self.mouse(1, 1, x, y)].concat()
    }
    fn mouse(&mut self, action: c_int, button: c_int, x: i64, y: i64) -> Vec<u8> {
        let (cols, rows) = (self.columns() as i64, self.lines() as i64);
        let cell = |v: i64, most: i64| v.clamp(0, most - 1) as f32 * 10.0 + 5.0;
        // Cells of any size do: it is asked in the same.
        let z = Screen { size: size_of::<Screen>(), pixels: [cols as u32 * 10, rows as u32 * 10, 10, 10, 0, 0, 0, 0] };
        let mut b = [0u8; 64];
        // SAFETY: as in `key`.
        unsafe {
            let (mut e, mut enc, mut n) = (null_mut(), null_mut(), 0);
            assert_eq!((ghostty_mouse_event_new(null(), &mut e), ghostty_mouse_encoder_new(null(), &mut enc)), (0, 0));
            ghostty_mouse_event_set_action(e, action);
            ghostty_mouse_event_set_button(e, button);
            ghostty_mouse_event_set_position(e, Position(cell(x, cols), cell(y, rows)));
            ghostty_mouse_encoder_set_from_terminal(enc, self.t);
            ghostty_mouse_encoder_set(enc, 3, (&raw const z).cast());
            let r = ghostty_mouse_encoder_encode(enc, e, b.as_mut_ptr(), b.len(), &mut n);
            ghostty_mouse_event_free(e);
            ghostty_mouse_encoder_free(enc);
            if r == 0 { b[..n].to_vec() } else { vec![] }
        }
    }

    /// Text of several lines, or with tabs, goes in as a paste.
    pub fn text(&mut self, s: &str) -> Vec<u8> {
        if !s.contains(['\n', '\t']) {
            return s.as_bytes().to_vec();
        }
        let (mut from, mut n) = (s.as_bytes().to_vec(), 0);
        let mut to = vec![0u8; from.len() + 32];
        // SAFETY: as much room as is said, and more than the marks around it take.
        let r = unsafe { ghostty_paste_encode(from.as_mut_ptr(), from.len(), self.mode(2004), to.as_mut_ptr(), to.len(), &mut n) };
        assert_eq!(r, 0);
        to.truncate(n);
        to
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire::Size;

    #[test]
    fn keys_mice_and_pastes() {
        let mut c = Core::new(Size { cols: 80, rows: 24, width: 0, height: 0 });
        let key = |c: &mut Core, n: &str| String::from_utf8(c.key(Key::named(n).unwrap())).unwrap();
        for (n, is) in [
            ("enter", "\r"), ("escape", "\x1b"), ("tab", "\t"), ("shift+tab", "\x1b[Z"), ("ctrl+c", "\x03"), ("ctrl+[", "\x1b"), ("up", "\x1b[A"), ("ctrl+right", "\x1b[1;5C"),
            ("backspace", "\x7f"), ("delete", "\x1b[3~"), ("pageup", "\x1b[5~"), ("f5", "\x1b[15~"), ("alt+b", "\x1bb"), ("alt+B", "\x1bB"), ("home", "\x1b[H"), ("space", " "),
        ] {
            assert_eq!(key(&mut c, n), is, "{n}");
        }
        assert!(["a", "cmd+c", "shift+a", "", "ctrl+", "ctrl+é", "up+ctrl", "alt+ "].iter().all(|n| Key::named(n).is_none()));
        // As the program has set it.
        c.write(b"\x1b[?1h");
        assert_eq!(key(&mut c, "up"), "\x1bOA");
        c.write(b"\x1b[?1l\x1b[>1u");
        assert_eq!((key(&mut c, "escape"), key(&mut c, "shift+enter")), ("\x1b[27u".into(), "\x1b[13;2u".into()));
        c.write(b"\x1b[<u");

        assert_eq!((c.text("中文 a"), c.text("a\nb")), ("中文 a".into(), b"a\rb".to_vec()));
        c.write(b"\x1b[?2004h");
        assert_eq!(c.text("a\n\x1b[201~b"), b"\x1b[200~a\n [201~b\x1b[201~");

        assert!(c.wheel(2, 1, 1).is_empty() && c.click(1, 1).is_empty());
        c.write(b"\x1b[?1049h");
        assert_eq!((c.wheel(2, 1, 1), c.wheel(-1, 1, 1)), (b"\x1b[A\x1b[A".to_vec(), b"\x1b[B".to_vec()));
        c.write(b"\x1b[?1002h\x1b[?1006h");
        assert_eq!((c.wheel(1, 4, 2), c.wheel(-2, 0, 99)), (b"\x1b[<64;5;3M".to_vec(), b"\x1b[<65;1;24M\x1b[<65;1;24M".to_vec()));
        assert_eq!(c.click(79, 23), b"\x1b[<0;80;24M\x1b[<0;80;24m");
    }
}

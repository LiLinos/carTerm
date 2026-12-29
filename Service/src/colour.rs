//! Colours plain output as carTerm does (technical-design.md §4.8, §23.8), for devices that look
//! while it is closed: the same rules, which it sends along, by the same engine, macOS's own
//! (ICU). Also what `OutputHighlighter` in the app does besides: takes back what a program that
//! was killed left behind (§4.7).
use crate::log;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::ffi::{c_int, c_void};
use std::ops::Range;
use std::ptr::null_mut;
use std::sync::{Arc, RwLock};

#[derive(Clone, Debug, PartialEq, Deserialize, Serialize)]
pub struct Rules {
    /// Colours are wanted; without, only what follows from having entries of the colour table.
    pub on: bool,
    /// In full-screen programs as well.
    pub full: bool,
    pub pattern: String,
    /// The rule that each group in it stands for.
    pub groups: Vec<String>,
    /// The names of folders and links in `ls -l`, its first group.
    pub names: String,
    /// The entry of the colour table for each rule: the terminal's look gives its colour.
    pub entries: BTreeMap<String, u8>,
}

#[link(name = "icucore")]
unsafe extern "C" {
    fn uregex_open(p: *const u16, n: i32, flags: u32, at: *mut c_void, status: *mut c_int) -> *mut c_void;
    fn uregex_clone(r: *mut c_void, status: *mut c_int) -> *mut c_void;
    fn uregex_close(r: *mut c_void);
    fn uregex_setText(r: *mut c_void, p: *const u16, n: i32, status: *mut c_int);
    fn uregex_findNext(r: *mut c_void, status: *mut c_int) -> i8;
    fn uregex_groupCount(r: *mut c_void, status: *mut c_int) -> i32;
    fn uregex_start(r: *mut c_void, group: i32, status: *mut c_int) -> i32;
    fn uregex_end(r: *mut c_void, group: i32, status: *mut c_int) -> i32;
}

struct Regex(*mut c_void);
// SAFETY: one that is shared is only cloned, which the library allows.
unsafe impl Send for Regex {}
unsafe impl Sync for Regex {}
impl Drop for Regex {
    fn drop(&mut self) {
        // SAFETY: opened or cloned, closed once.
        unsafe { uregex_close(self.0) }
    }
}
impl Regex {
    fn new(p: &str) -> Option<Regex> {
        let (p, mut s) = (p.encode_utf16().collect::<Vec<_>>(), 0);
        // SAFETY: it copies the pattern.
        let r = Regex(unsafe { uregex_open(p.as_ptr(), p.len() as i32, 0, null_mut(), &mut s) });
        (s <= 0).then_some(r)
    }
    /// For another thread.
    fn copy(&self) -> Regex {
        let mut s = 0;
        // SAFETY: plain call.
        Regex(unsafe { uregex_clone(self.0, &mut s) })
    }
    /// Each match, and the first of its groups that took part.
    fn all(&self, text: &[u16]) -> Vec<(Range<usize>, usize, Range<usize>)> {
        let (mut s, mut found) = (0, vec![]);
        // SAFETY: the text is there until the last call that reads it.
        unsafe {
            uregex_setText(self.0, text.as_ptr(), text.len() as i32, &mut s);
            let groups = uregex_groupCount(self.0, &mut s);
            let mut part = |g| (uregex_start(self.0, g, &mut s).max(0) as usize)..(uregex_end(self.0, g, &mut s).max(0) as usize);
            let mut s = 0;
            while s <= 0 && uregex_findNext(self.0, &mut s) != 0 {
                if let Some(g) = (1..=groups).find(|g| part(*g).end > 0 && !part(*g).is_empty()) {
                    found.push((part(0), g as usize - 1, part(g)));
                }
            }
        }
        found
    }
}

/// `Rules`, ready.
pub struct Ready {
    rules: Rules,
    all: Regex,
    names: Regex,
    /// For each group its rule, by the first group of the same.
    same: Vec<usize>,
}
static READY: RwLock<Option<Arc<Ready>>> = RwLock::new(None);

/// What terminals go by from now on.
pub fn set(r: Option<Rules>) {
    let mut now = READY.write().unwrap();
    if now.as_ref().map(|n| &n.rules) != r.as_ref() {
        *now = r.and_then(Ready::new);
    }
}
pub fn ready() -> Option<Arc<Ready>> {
    READY.read().unwrap().clone()
}

impl Ready {
    fn new(rules: Rules) -> Option<Arc<Ready>> {
        let both = Regex::new(&rules.pattern).zip(Regex::new(&rules.names));
        let whole = rules.groups.iter().map(String::as_str).chain(["info", "warn", "success"]).all(|g| rules.entries.contains_key(g));
        let Some((all, names)) = both.filter(|_| whole) else {
            log("web: the rules for colours are not understood", true);
            return None;
        };
        let same = rules.groups.iter().map(|g| rules.groups.iter().position(|x| x == g).unwrap()).collect();
        Some(Arc::new(Ready { rules, all, names, same }))
    }
    fn on(&self, rule: &str) -> String {
        format!("\x1b[38;5;{}m", self.rules.entries[rule])
    }
}

#[derive(Clone, Copy, PartialEq)]
enum State { Ground, Esc, Between, Csi, Osc, OscEsc, Text, TextEsc }

/// What changes keys and the mouse, hides the cursor or cuts long lines.
const LEFT_ON: [u16; 16] = [1, 7, 9, 25, 66, 1000, 1002, 1003, 1004, 1005, 1006, 1015, 1016, 2004, 2031, 2048];

#[derive(Clone, Default)]
struct Modes {
    on: Vec<u16>,
    /// How many programs have asked for keys of their own.
    keys: usize,
}

/// Counted as in the app: this much in this time (ns) is bulk output, and passes as it is.
const WINDOW: u64 = 100_000_000;
const BULK: u64 = 25_600;
const WORD: usize = 128;

/// One terminal's output, on its way.
pub struct Tint {
    pub by: Arc<Ready>,
    all: Regex,
    names: Regex,
    state: State,
    params: Vec<u8>,
    /// The program has set a colour, reverse video, a weight.
    fg: bool,
    inverse: bool,
    weight: bool,
    /// The beginning of a sequence that has not ended yet; neither the terminal nor a device has it.
    pub held: Vec<u8>,
    /// The word before the cursor and the rule it got.
    word: Vec<u8>,
    rule: Option<usize>,
    other: bool,
    how: String,
    /// `CSI 3 J` came, and no text since.
    erased: bool,
    following: String,
    osc: Vec<u8>,
    modes: Modes,
    /// As the command began.
    before: Modes,
    window: (u64, u64),
    bulk: bool,
}

impl Tint {
    /// For a terminal between two sequences: `pen`, what is set for text; `mode`, which modes.
    pub fn new(by: Arc<Ready>, pen: &str, other: bool, mode: impl Fn(u16) -> bool) -> Tint {
        let modes = Modes { on: LEFT_ON.into_iter().filter(|m| mode(*m)).collect(), keys: 0 };
        // What a full-screen program has set is not the shell's.
        let before = if other { Modes { on: vec![7, 25], keys: 0 } } else { modes.clone() };
        let (all, names) = (by.all.copy(), by.names.copy());
        let mut t = Tint {
            by, all, names, state: State::Ground, params: vec![], fg: false, inverse: false, weight: false, held: vec![], word: vec![], rule: None, other, how: "1049".into(),
            erased: false, following: String::new(), osc: vec![], modes, before, window: (0, 0), bulk: false,
        };
        t.sgr(pen);
        t
    }
    pub fn rests(&self) -> bool {
        self.state == State::Ground
    }

    fn is_bulk(&mut self, n: usize, at: u64) -> bool {
        let gone = at - self.window.0.min(at);
        if gone >= WINDOW {
            self.bulk = self.window.1 as u128 * WINDOW as u128 >= BULK as u128 * gone as u128;
            self.window = (at, 0);
        }
        self.window.1 += n as u64;
        self.bulk |= self.window.1 >= BULK;
        self.bulk
    }

    /// `at`: nanoseconds, by any clock. `shell`: whether a shell is in front.
    pub fn process(&mut self, b: &[u8], at: u64, shell: impl Fn() -> bool) -> Vec<u8> {
        let plain = self.is_bulk(b.len(), at) || !self.by.rules.on;
        let mut out = std::mem::take(&mut self.held);
        out.reserve(b.len() + b.len() / 4);
        if plain {
            self.forget();
        }
        // Where the sequence being read begins in `out`.
        let mut sequence = 0;
        let mut run = None;
        for (i, &c) in b.iter().enumerate() {
            match self.state {
                State::Ground => {
                    if c >= 0x20 && c != 0x7f || c == b'\t' {
                        run = run.or(Some(i));
                        continue;
                    }
                    if let Some(s) = run.take() {
                        self.text(&b[s..i], plain, &mut out);
                    }
                    if c == 0x1b {
                        self.state = State::Esc;
                        sequence = out.len();
                    } else {
                        self.moved(c);
                    }
                    out.push(c);
                }
                State::Esc => {
                    out.push(c);
                    self.state = match c {
                        b'[' => { self.params.clear(); State::Csi }
                        b']' => { self.osc.clear(); State::Osc }
                        b'P' | b'X' | b'^' | b'_' => State::Text,
                        0x20..=0x2f => State::Between,
                        b'c' => {
                            (self.other, self.modes) = (false, Modes { on: vec![7, 25], keys: 0 });
                            State::Ground
                        }
                        _ => State::Ground,
                    };
                }
                State::Between => {
                    out.push(c);
                    if !(0x20..=0x2f).contains(&c) { self.state = State::Ground }
                }
                State::Csi => {
                    out.push(c);
                    if (0x40..=0x7e).contains(&c) {
                        if let Some(said) = self.csi(c) {
                            out.truncate(sequence);
                            out.extend(said.bytes());
                        }
                        self.state = State::Ground;
                        out.extend(std::mem::take(&mut self.following).bytes());
                    } else {
                        self.params.push(c);
                    }
                }
                State::Osc => {
                    out.push(c);
                    match c {
                        0x07 | 0x1b => {
                            self.command(&shell);
                            self.state = if c == 0x07 { State::Ground } else { State::OscEsc };
                        }
                        _ if self.osc.len() < 8 => self.osc.push(c),
                        _ => {}
                    }
                    if self.state == State::Ground { out.extend(std::mem::take(&mut self.following).bytes()) }
                }
                State::OscEsc => {
                    out.push(c);
                    self.state = if c == b'\\' { State::Ground } else { State::Osc };
                    if self.state == State::Ground { out.extend(std::mem::take(&mut self.following).bytes()) }
                }
                State::Text => {
                    out.push(c);
                    if c == 0x1b { self.state = State::TextEsc }
                }
                State::TextEsc => {
                    out.push(c);
                    self.state = if c == b'\\' { State::Ground } else { State::Text };
                }
            }
        }
        if let Some(s) = run {
            self.text(&b[s..], plain, &mut out);
        }
        if self.state == State::Csi {
            self.held = out.split_off(sequence);
        }
        out
    }

    fn text(&mut self, run: &[u8], plain: bool, out: &mut Vec<u8>) {
        self.erased = false;
        if plain {
            return out.extend(run);
        }
        let mut rule = None;
        let (head, tail) = broken_ends(run);
        let whole = std::str::from_utf8(&run[head..run.len() - tail]);
        let may = !self.fg && !self.inverse && (!self.other || self.by.rules.full);
        match whole.ok().filter(|_| may).and_then(|w| self.coloured(w, head == 0)) {
            Some((s, last)) => {
                out.extend(&run[..head]);
                out.extend(s.bytes());
                out.extend(&run[run.len() - tail..]);
                rule = last.filter(|_| tail == 0);
            }
            None => out.extend(run),
        }
        self.rule = rule;
        match run.iter().rposition(|c| [b' ', b'\t'].contains(c)) {
            Some(i) => {
                let rest = &run[i + 1..];
                self.word = rest[rest.len().saturating_sub(WORD)..].to_vec();
            }
            None => {
                self.word.extend(run);
                let over = self.word.len().saturating_sub(WORD);
                self.word.drain(..over);
            }
        }
    }

    /// With colours, and the rule that its last word got; None: nothing matched. The rules see
    /// the word it goes on with; what they match across that seam is coloured from there on
    /// when its beginning got the same colour, and left alone otherwise.
    fn coloured(&self, text: &str, goes_on: bool) -> Option<(String, Option<usize>)> {
        let mut t: Vec<u16> = if goes_on { String::from_utf8_lossy(&self.word).encode_utf16().collect() } else { vec![] };
        let start = t.len();
        t.extend(text.encode_utf16());
        let groups = &self.by.rules.groups;
        let name = if start == 0 { self.names.all(&t).into_iter().next().map(|m| m.2) } else { None };
        let mut found: Vec<(Range<usize>, Option<usize>)> = vec![];
        for (r, g, _) in self.all.all(&t) {
            let g = self.by.same[g];
            if name.as_ref().is_some_and(|n| n.start < r.end && r.start < n.end) || r.end <= start {
                continue;
            }
            if r.start >= start {
                found.push((r, Some(g)));
            } else if self.rule == Some(g) && groups[g] != "permissions" {
                found.push((start..r.end, Some(g)));
            }
        }
        if let Some(n) = name {
            found.push((n, None));
            found.sort_by_key(|f| f.0.start);
        }
        let info = groups.iter().position(|g| g == "info");
        let last = found.last().and_then(|(r, g)| if r.end == t.len() { g.or(info) } else { None });
        let (mut out, mut at) = (String::with_capacity(text.len() * 2), start);
        let said = |r: Range<usize>| String::from_utf16_lossy(&t[r]);
        for (r, g) in &found {
            out += &said(at..r.start);
            let s = said(r.clone());
            match g.map_or("info", |g| groups[g].as_str()) {
                "permissions" => for (i, c) in s.chars().enumerate() {
                    let rule = match c {
                        '-' if i == 0 => None,
                        _ if i == 0 => Some("permissions"),
                        'r' => Some("info"),
                        'w' => Some("warn"),
                        'x' | 's' | 'S' | 't' | 'T' => Some("success"),
                        _ => None,
                    };
                    match rule {
                        Some(r) => out += &format!("{}{c}\x1b[39m", self.by.on(r)),
                        None => out.push(c),
                    }
                },
                "error" if !self.weight => out += &format!("\x1b[1;38;5;{}m{s}\x1b[22;39m", self.by.rules.entries["error"]),
                rule => out += &format!("{}{s}\x1b[39m", self.by.on(rule)),
            }
            at = r.end;
        }
        out += &said(at..t.len());
        (!found.is_empty()).then_some((out, last))
    }

    fn forget(&mut self) {
        self.word.clear();
        self.rule = None;
    }
    fn moved(&mut self, c: u8) {
        match c {
            0x08 => {
                while self.word.pop().is_some_and(|c| c & 0xc0 == 0x80) {}
                self.rule = None;
            }
            0x07 | 0x0e | 0x0f => {}
            _ => self.forget(),
        }
    }

    /// What to say instead, when a program names an entry of the colour table that is taken.
    fn csi(&mut self, end: u8) -> Option<String> {
        let text = String::from_utf8_lossy(&self.params).into_owned();
        match end {
            b'D' => for _ in 0..text.parse().unwrap_or(1).clamp(1, self.word.len().max(1)) { self.moved(0x08) },
            b'm' | b'K' | b'J' | b'P' | b'@' | b'X' | b'h' | b'l' | b'q' | b'n' | b'p' => {}
            b'u' if !text.is_empty() => {}
            _ => self.forget(),
        }
        match end {
            b'm' if !text.starts_with(['<', '=', '>', '?']) => {
                self.sgr(&text);
                return self.in_full(&text);
            }
            // The history once more: see `OutputHighlighter`.
            b'J' if !self.other => {
                if text == "2" && self.erased { self.following = "\x1b[3J".into() }
                self.erased = text == "3";
            }
            b'h' | b'l' if text.starts_with('?') => for m in text[1..].split(';') {
                if ["1049", "1047", "47"].contains(&m) {
                    (self.other, self.how) = (end == b'h', m.into());
                    self.forget();
                } else if let Some(m) = m.parse().ok().filter(|m| LEFT_ON.contains(m)) {
                    self.modes.on.retain(|x| *x != m);
                    if end == b'h' { self.modes.on.push(m) }
                }
            },
            // The other screen has its own.
            b'u' if !self.other => match text.split_at_checked(1) {
                Some((">", _)) => self.modes.keys += 1,
                Some(("<", n)) => self.modes.keys = self.modes.keys.saturating_sub(n.parse().unwrap_or(1).max(1)),
                _ => {}
            },
            _ => {}
        }
        None
    }

    fn sgr(&mut self, text: &str) {
        let p: Vec<&str> = text.split(';').collect();
        let mut i = 0;
        while i < p.len() {
            match p[i].split(':').next().unwrap_or("").parse().unwrap_or(0) {
                0 => (self.fg, self.inverse, self.weight) = (false, false, false),
                1 | 2 => self.weight = true,
                22 => self.weight = false,
                7 => self.inverse = true,
                27 => self.inverse = false,
                30..=37 | 90..=97 => self.fg = true,
                39 => self.fg = false,
                n @ (38 | 48 | 58) => {
                    self.fg |= n == 38;
                    if !p[i].contains(':') {
                        i += match p.get(i + 1) { Some(&"5") => 2, Some(&"2") => 4, _ => 0 };
                    }
                }
                _ => {}
            }
            i += 1;
        }
    }

    /// As the colour that a program expects at an entry carTerm has taken.
    fn in_full(&self, text: &str) -> Option<String> {
        let direct = |kind: &str, n: &str| {
            let n = n.parse::<u8>().ok().filter(|n| self.by.rules.entries.values().any(|e| e == n))? - 16;
            let level = |v: u8| if v == 0 { 0 } else { 55 + 40 * v };
            Some(format!("{kind};2;{};{};{}", level(n / 36), level(n / 6 % 6), level(n % 6)))
        };
        let (p, mut out, mut i, mut any) = (text.split(';').collect::<Vec<_>>(), vec![], 0, false);
        while i < p.len() {
            let parts: Vec<&str> = p[i].split(':').collect();
            let (said, n) = match parts[..] {
                [k @ ("38" | "48" | "58"), "5", n, ..] => (direct(k, n), 1),
                [k @ ("38" | "48" | "58")] => match p.get(i + 1) {
                    Some(&"5") if i + 2 < p.len() => (direct(k, p[i + 2]), 3),
                    Some(&"2") => (None, 5),
                    _ => (None, 1),
                },
                _ => (None, 1),
            };
            any |= said.is_some();
            out.push(said.unwrap_or_else(|| p[i..(i + n).min(p.len())].join(";")));
            i += n;
        }
        any.then(|| format!("\x1b[{}m", out.join(";")))
    }

    /// A command began, or has ended: what it changed and did not change back.
    fn command(&mut self, shell: impl Fn() -> bool) {
        match self.osc.get(..5) {
            Some(b"133;C") if !self.other => self.before = self.modes.clone(),
            // A full-screen program may show a shell of its own.
            Some(b"133;D") if !self.other || shell() => {
                if std::mem::take(&mut self.other) {
                    self.following = format!("\x1b[?{}l", self.how);
                }
                for m in LEFT_ON {
                    let on = self.before.on.contains(&m);
                    if self.modes.on.contains(&m) != on {
                        self.following += &format!("\x1b[?{m}{}", if on { 'h' } else { 'l' });
                    }
                }
                if self.modes.keys > self.before.keys {
                    self.following += &format!("\x1b[<{}u", self.modes.keys - self.before.keys);
                }
                self.modes = self.before.clone();
            }
            _ => {}
        }
    }
}

/// The bytes at either end that are part of a character cut in two.
fn broken_ends(run: &[u8]) -> (usize, usize) {
    let head = run.iter().take(3).take_while(|c| *c & 0xc0 == 0x80).count();
    for back in 1..=3.min(run.len() - head) {
        let c = run[run.len() - back];
        if c & 0xc0 != 0x80 {
            let n = match c { 0xf0.. => 4, 0xe0.. => 3, 0xc0.. => 2, _ => 1 };
            return (head, if n > back { back } else { 0 });
        }
    }
    (head, 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What carTerm makes of the same output (`OutputHighlighterTests` writes the file).
    #[test]
    fn as_the_app_does() {
        #[derive(Deserialize)]
        struct Case { full: bool, pieces: Vec<String>, said: Vec<String> }
        #[derive(Deserialize)]
        struct All { rules: Rules, cases: Vec<Case> }
        let all: All = serde_json::from_str(include_str!("../tests/colour.json")).unwrap();
        let bytes = |s: &str| s.chars().map(|c| c as u8).collect::<Vec<u8>>();
        for c in all.cases {
            let by = Ready::new(Rules { full: c.full, ..all.rules.clone() }).unwrap();
            let mut t = Tint::new(by, "0", false, |m| [7, 25].contains(&m));
            for (i, (p, want)) in c.pieces.iter().zip(&c.said).enumerate() {
                let got = t.process(&bytes(p), (i as u64 + 1) * 1_000_000_000, || true);
                assert_eq!(String::from_utf8_lossy(&got), String::from_utf8_lossy(&bytes(want)), "{i} of {:?}", c.pieces);
            }
        }
    }
}

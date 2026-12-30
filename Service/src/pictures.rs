//! Pictures for devices while carTerm is closed (technical-design.md §21.10, §23.8), as
//! `TerminalPictures` in the app has them.
use crate::sys;
use std::borrow::Cow;
use std::collections::{BTreeMap, HashMap};
use std::sync::{Arc, Mutex};

/// By their content: a program that draws one again and again has it here once.
#[derive(Default)]
struct Store {
    kept: BTreeMap<String, (Arc<Vec<u8>>, u64)>,
    bytes: usize,
    clock: u64,
}
static STORE: Mutex<Store> = Mutex::new(Store { kept: BTreeMap::new(), bytes: 0, clock: 0 });
/// Thumbnails, and what has been tapped last.
const ROOM: usize = 8 << 20;

/// Its name.
pub fn add(d: Vec<u8>) -> String {
    let name: String = sys::sha256(&d)[..16].iter().map(|b| format!("{b:02x}")).collect();
    let mut s = STORE.lock().unwrap();
    s.clock += 1;
    let (now, size) = (s.clock, d.len());
    match s.kept.get_mut(&name) {
        Some(k) => k.1 = now,
        None => {
            s.kept.insert(name.clone(), (Arc::new(d), now));
            s.bytes += size;
        }
    }
    while s.bytes > ROOM && s.kept.len() > 1 {
        let old = s.kept.iter().min_by_key(|k| k.1.1).map(|k| k.0.clone()).unwrap();
        s.bytes -= s.kept.remove(&old).map_or(0, |k| k.0.len());
    }
    name
}

/// What browsers show as it is, and its type.
pub fn find(name: &str) -> Option<(&'static str, Arc<Vec<u8>>)> {
    let mut s = STORE.lock().unwrap();
    s.clock += 1;
    let now = s.clock;
    let k = s.kept.get_mut(name)?;
    k.1 = now;
    let d = k.0.clone();
    kind(&d).map(|k| (k, d))
}
/// By how it begins. Safari shows all of them, others not the last ones.
pub fn kind(d: &[u8]) -> Option<&'static str> {
    Some(match d {
        [0x89, b'P', b'N', b'G', ..] => "image/png",
        [0xff, 0xd8, 0xff, ..] => "image/jpeg",
        [b'G', b'I', b'F', b'8', ..] => "image/gif",
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => "image/webp",
        [b'%', b'P', b'D', b'F', b'-', ..] => PDF,
        [b'B', b'M', ..] => "image/bmp",
        [b'I', b'I', b'*', 0, ..] | [b'M', b'M', 0, b'*', ..] => "image/tiff",
        [_, _, _, _, b'f', b't', b'y', b'p', brand @ ..] => match brand.get(..4)? {
            b"avif" | b"avis" => "image/avif",
            b"heic" | b"heix" | b"heim" | b"heis" | b"hevc" | b"mif1" | b"msf1" => "image/heic",
            _ => return None,
        },
        _ => return None,
    })
}
pub const PDF: &str = "application/pdf";
/// The page is not open to devices any more.
pub fn forget() {
    *STORE.lock().unwrap() = Store::default();
}

#[derive(Clone, Copy, Default, PartialEq)]
enum At { #[default] Ground, Esc, Apc, Body, BodyEsc }

/// Takes the pictures out of a terminal's output: those of the kitty graphics protocol that are
/// shown by placeholder characters in the text, sent as PNG in the output itself. A device gets a
/// note in place of each, `OSC 7599 ; number ; name ; columns ; rows ; width ; height`. Others
/// are left out: the page could not show them.
#[derive(Default)]
pub struct Filter {
    at: At,
    body: Vec<u8>,
    /// By the numbers the program gave them: name, width, height.
    known: HashMap<u32, (String, u32, u32)>,
    /// Of what is shown now, for a device that has just come.
    notes: BTreeMap<u32, String>,
    coming: Option<Coming>,
}
/// Comes in several sequences; number 0: one that is not for us.
struct Coming {
    number: u32,
    keys: HashMap<u8, i64>,
    text: Vec<u8>,
}
const LONGEST: usize = 24 << 20;

impl Filter {
    pub fn notes(&self) -> impl Iterator<Item = u8> + '_ {
        self.notes.values().flat_map(|n| n.bytes())
    }

    pub fn take<'a>(&mut self, b: Cow<'a, [u8]>) -> Cow<'a, [u8]> {
        if self.at == At::Ground && !b.ends_with(b"\x1b") && !b.windows(2).any(|w| w == b"\x1b_") {
            return b;
        }
        let (mut out, mut i) = (Vec::with_capacity(b.len()), 0);
        while i < b.len() {
            let c = b[i];
            let until = |i: usize| b[i..].iter().position(|c| *c == 0x1b).map_or(b.len(), |n| i + n);
            match self.at {
                At::Ground => {
                    let e = until(i);
                    out.extend(&b[i..e]);
                    if e < b.len() { self.at = At::Esc }
                    i = e;
                }
                At::Esc if c == b'_' => self.at = At::Apc,
                At::Esc => {
                    out.push(0x1b);
                    if c != 0x1b {
                        out.push(c);
                        self.at = At::Ground;
                    }
                }
                At::Apc if c == b'G' => {
                    self.body.clear();
                    self.at = At::Body;
                }
                At::Apc => {
                    out.extend(b"\x1b_");
                    if c != 0x1b { out.push(c) }
                    self.at = if c == 0x1b { At::Esc } else { At::Ground };
                }
                At::Body => {
                    let e = until(i);
                    // Too long: thrown away up to its end.
                    if self.body.len() <= LONGEST { self.body.extend(&b[i..e]) }
                    if e < b.len() { self.at = At::BodyEsc }
                    i = e;
                }
                // ESC \ ends it, and so does any other sequence.
                At::BodyEsc if c == b'\\' => {
                    self.at = At::Ground;
                    let body = std::mem::take(&mut self.body);
                    if body.len() <= LONGEST && let Some(n) = self.ended(&body) { out.extend(n.bytes()) }
                }
                At::BodyEsc => {
                    self.at = At::Esc;
                    continue;
                }
            }
            i += 1;
        }
        Cow::Owned(out)
    }

    fn ended(&mut self, b: &[u8]) -> Option<String> {
        let (head, text) = b.split_at(b.iter().position(|c| *c == b';').unwrap_or(b.len()));
        let text = text.get(1..).unwrap_or(b"");
        let (mut keys, mut action, mut way, mut what, mut packed, mut begins) = (HashMap::new(), b't', b'd', b'a', false, false);
        for p in head.split(|c| *c == b',') {
            let [k, b'=', v @ ..] = p else { continue };
            let first = v.first().copied();
            let n = std::str::from_utf8(v).ok().and_then(|v| v.parse::<i64>().ok());
            match k {
                b'a' => (action, begins) = (first.unwrap_or(b't'), true),
                b't' => way = first.unwrap_or(b'd'),
                b'd' => what = first.unwrap_or(b'a'),
                b'o' => packed = true,
                _ => {
                    begins |= *k == b'f';
                    if let Some(n) = n { keys.insert(*k, n); }
                }
            }
        }
        let more = keys.get(&b'm') == Some(&1);
        let mut c = match self.coming.take() {
            Some(mut c) if !begins => {
                if c.text.len() + text.len() > LONGEST { c.number = 0 }
                if c.number == 0 { c.text.clear() } else { c.text.extend(text) }
                c
            }
            _ => {
                let number = keys.get(&b'i').map_or(0, |n| (*n).clamp(0, u32::MAX as i64) as u32);
                match action {
                    b't' | b'T' => {
                        if action == b't' { keys.remove(&b'U'); }
                        let ours = keys.get(&b'f') == Some(&100) && way == b'd' && !packed;
                        Coming { number: if ours { number } else { 0 }, keys, text: text.to_vec() }
                    }
                    b'p' => return self.place(number, &keys),
                    b'd' => {
                        // The capital letter: and its data. Others do not touch those shown by placeholders.
                        if what == b'i' || what == b'I' { self.notes.remove(&number); }
                        if what == b'I' { self.known.remove(&number); }
                        return None;
                    }
                    _ => return None,
                }
            }
        };
        if more {
            self.coming = Some(c);
            return None;
        }
        let d = Some(std::mem::take(&mut c.text)).filter(|_| c.number != 0).and_then(|t| unbase64(&t))?;
        let (w, h) = size(&d)?;
        if self.known.len() > 500 {
            self.known.clear();
            self.notes.clear();
        }
        self.known.insert(c.number, (add(d), w, h));
        self.notes.remove(&c.number);
        self.place(c.number, &c.keys)
    }

    fn place(&mut self, number: u32, keys: &HashMap<u8, i64>) -> Option<String> {
        let (name, w, h) = self.known.get(&number)?;
        let at = |k: u8| keys.get(&k).copied().filter(|n| *n > 0);
        let (1, c, r) = (at(b'U')?, at(b'c')?, at(b'r')?) else { return None };
        let note = format!("\x1b]7599;{number};{name};{c};{r};{w};{h}\x1b\\");
        self.notes.insert(number, note.clone());
        Some(note)
    }
}

fn size(png: &[u8]) -> Option<(u32, u32)> {
    let b = png.get(..24).filter(|b| b.starts_with(b"\x89PNG\r\n\x1a\n"))?;
    let n = |i: usize| u32::from_be_bytes(b[i..i + 4].try_into().unwrap());
    (n(16) > 0 && n(20) > 0).then(|| (n(16), n(20)))
}

/// Other characters in it do not count.
fn unbase64(t: &[u8]) -> Option<Vec<u8>> {
    let (mut out, mut bits, mut n) = (Vec::with_capacity(t.len() / 4 * 3), 0u32, 0);
    for c in t {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => continue,
        };
        (bits, n) = (bits << 6 | v as u32, n + 6);
        if n >= 8 {
            n -= 8;
            out.push((bits >> n) as u8);
        }
    }
    (!out.is_empty()).then_some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAC0lEQVR4nGNgwAUAABoAAZeSHB4AAAAASUVORK5CYII=";

    fn all(f: &mut Filter, s: &str, n: usize) -> String {
        s.as_bytes().chunks(n).map(|c| String::from_utf8(f.take(Cow::Borrowed(c)).into_owned()).unwrap()).collect()
    }

    #[test]
    fn a_note_in_place_of_each() {
        let (a, b) = PNG.split_at(40);
        let s = format!("one\x1b_Ga=T,U=1,i=7,c=4,r=2,f=100,m=1;{a}\x1b\\\x1b_Gm=0;{b}\x1b\\two\x1b[1m\x1b_Xother\x1b\\\x1b\x1b[m\x1b_Ga=T,f=32,i=8;AAAA\x1b\\");
        let name = add(unbase64(PNG.as_bytes()).unwrap());
        let want = format!("one\x1b]7599;7;{name};4;2;3;2\x1b\\two\x1b[1m\x1b_Xother\x1b\\\x1b\x1b[m");
        for n in 1..s.len() {
            let mut f = Filter::default();
            assert_eq!(all(&mut f, &s, n), want, "by {n}");
            assert_eq!(String::from_utf8(f.notes().collect()).unwrap(), want[3..want.len() - "two\x1b[1m\x1b_Xother\x1b\\\x1b\x1b[m".len()]);
            // Placed again, and gone; one that another sequence cuts off.
            assert_eq!(all(&mut f, "\x1b_Ga=p,U=1,i=7,c=8,r=4\x1b\\\x1b_Ga=d,d=I,i=7\x1b\\\x1b_Ga=p,U=1,i=7,c=8,r=4\x1b\\\x1b_Gm=1;AA\x1b[mx", n), format!("\x1b]7599;7;{name};8;4;3;2\x1b\\\x1b[mx"));
            assert_eq!(f.notes().count(), 0);
        }
        assert_eq!(find(&name).map(|f| f.0), Some("image/png"));
    }
}

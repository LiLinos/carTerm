//! Files as a device's page sees and changes them, on the computer this runs on or on another
//! (technical-design.md §22.11, §23.7, §23.11). `WebFiles` in the app does the same on a Mac and over
//! SFTP, with the same words for the page. Nothing of them is kept on the device.
use crate::links::{plain, resolve};
use crate::os::{DirBuilderExt, FileExt, MetadataExt, OpenOptionsExt, own};
use crate::sftp::Sftp;
use crate::{os, pdf, pictures, sys};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use std::cmp::Ordering;
use std::fs::{self, File, Metadata, OpenOptions};
use std::io::{self, ErrorKind, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

/// What can be changed on a page; how much of a larger file is sent at a time; the longest line
/// that is set whole; how far a line is looked for; the largest picture.
const EDITABLE: usize = 512 << 10;
const PART: u64 = 256 << 10;
const LINE: usize = 20_000;
const FAR: u64 = 32 << 20;
const PICTURE: u64 = 20 << 20;
const MOST: usize = 5000;

/// What there is to know of a file without reading it.
#[derive(Clone, Default)]
pub struct Look {
    pub size: u64,
    /// Seconds since 1970; what is beyond them, where that is known.
    pub modified: i64,
    pub nanos: Option<i64>,
    pub mode: u32,
    pub owner: (u32, u32),
    /// By the system's own word, whatever its name.
    pub hidden: bool,
}
impl Look {
    pub fn is_dir(&self) -> bool {
        self.mode & 0o170_000 == 0o040_000
    }
    pub fn is_file(&self) -> bool {
        self.mode & 0o170_000 == 0o100_000
    }
}
impl From<Metadata> for Look {
    fn from(m: Metadata) -> Look {
        Look { size: m.len(), modified: m.mtime(), nanos: Some(m.mtime_nsec()), mode: m.mode(), owner: (m.uid(), m.gid()), hidden: false }
    }
}

/// Where they are: here, or on another machine.
pub enum Disk {
    Here,
    There(Mutex<Sftp>),
}
impl Disk {
    fn there(&self) -> Option<std::sync::MutexGuard<'_, Sftp>> {
        match self {
            Disk::Here => None,
            Disk::There(s) => Some(s.lock().unwrap()),
        }
    }
    /// What a link leads to.
    pub fn look(&self, path: &str) -> io::Result<Look> {
        self.there().map_or_else(|| fs::metadata(own(path)).map(Look::from), |mut s| s.look(path))
    }
    pub fn list(&self, path: &str) -> io::Result<Vec<(String, Look)>> {
        if let Some(mut s) = self.there() {
            return s.list(path);
        }
        let look = |e: &fs::DirEntry| Look { hidden: os::is_hidden(e), ..fs::metadata(e.path()).or_else(|_| e.metadata()).map(Look::from).unwrap_or_default() };
        #[cfg(windows)]
        if path == "/" {
            return Ok(os::drives().into_iter().map(|d| (d, Look { mode: 0o040_755, ..Look::default() })).collect());
        }
        Ok(fs::read_dir(own(path))?.flatten().map(|e| (e.file_name().to_string_lossy().into_owned(), look(&e))).collect())
    }
    pub fn read(&self, path: &str, from: u64, count: usize) -> io::Result<Vec<u8>> {
        self.there().map_or_else(|| read(path, from, count), |mut s| s.read(path, from, count))
    }
    fn may_write(&self, path: &str) -> bool {
        self.there().map_or_else(|| os::may_write(path), |mut s| s.may_write(path))
    }
    pub fn real(&self, path: &str) -> io::Result<String> {
        self.there().map_or_else(|| fs::canonicalize(own(path)).map(|p| os::said(&p)), |mut s| s.real(path))
    }
    pub fn replace(&self, path: &str, d: &[u8]) -> io::Result<()> {
        self.there().map_or_else(|| replace(path, d), |mut s| s.replace(path, d))
    }
    /// As `Sftp::takes`.
    pub fn takes(&self, path: &str, mode: u32, next: &mut dyn FnMut() -> io::Result<Vec<u8>>) -> io::Result<()> {
        if let Some(mut s) = self.there() {
            return s.takes(path, mode, next);
        }
        let place = own(path);
        let new = place.with_file_name(format!(".{}.carterm-tmp", sys::hex(&sys::random::<6>())));
        let mut all = || {
            let mut f = OpenOptions::new().write(true).create_new(true).mode(mode).open(&new)?;
            loop {
                let d = next()?;
                if d.is_empty() {
                    break;
                }
                f.write_all(&d)?;
            }
            drop(f);
            fs::rename(&new, &place)
        };
        all().inspect_err(|_| _ = fs::remove_file(&new))
    }
}

pub struct Files {
    pub disk: Disk,
    /// None: this computer.
    pub host: Option<String>,
    /// Only to be looked at.
    pub red: bool,
    pub home: String,
    /// What was written on a page and not saved yet: one file each.
    pub drafts: PathBuf,
}

#[derive(Serialize)]
struct Item {
    n: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    d: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    s: Option<u64>,
    m: i64,
    /// Hidden, and not by a dot.
    #[serde(skip_serializing_if = "Option::is_none")]
    h: Option<bool>,
}

#[derive(Deserialize, Serialize)]
struct Draft {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    host: Option<String>,
    path: String,
    text: String,
    /// Of the text it was made from.
    tag: String,
    /// Seconds since 1970.
    at: f64,
}

/// Which part of a large file: from there on, up to there (-1: its end), or with that line.
#[derive(Clone, Copy, Default)]
pub struct Part {
    pub from: Option<i64>,
    pub until: Option<i64>,
    pub line: Option<i64>,
    /// Of a PDF.
    pub page: Option<i64>,
}

struct Text {
    text: String,
    from: u64,
    to: u64,
    first: Option<i64>,
    fixed: Option<&'static str>,
    crlf: bool,
}
enum Content {
    Folder,
    Text(Text),
    Binary,
    Same,
}
struct Found {
    content: Content,
    size: u64,
    modified: i64,
    tag: String,
}

fn hash(b: &[u8]) -> String {
    sys::hex(&sys::sha256(b)[..12])
}
fn why(e: &io::Error) -> String {
    match e.kind() {
        ErrorKind::NotFound | ErrorKind::NotADirectory => "missing".into(),
        ErrorKind::PermissionDenied | ErrorKind::ReadOnlyFilesystem => "denied".into(),
        ErrorKind::NotConnected => "connect".into(),
        // Without the number behind it.
        _ => e.to_string().split(" (os error").next().unwrap_or("").into(),
    }
}

/// By name as people sort them: `b9` before `b10`, whatever the case.
fn by_name(a: &str, b: &str) -> Ordering {
    let (mut x, mut y) = (a.chars().flat_map(char::to_lowercase).peekable(), b.chars().flat_map(char::to_lowercase).peekable());
    loop {
        let r = match (x.peek().copied(), y.peek().copied()) {
            (None, None) => return a.cmp(b),
            (None, _) => return Ordering::Less,
            (_, None) => return Ordering::Greater,
            (Some(c), Some(d)) if c.is_ascii_digit() && d.is_ascii_digit() => {
                let (mut n, mut m) = (String::new(), String::new());
                while let Some(c) = x.next_if(char::is_ascii_digit) {
                    n.push(c);
                }
                while let Some(c) = y.next_if(char::is_ascii_digit) {
                    m.push(c);
                }
                let (n, m) = (n.trim_start_matches('0'), m.trim_start_matches('0'));
                n.len().cmp(&m.len()).then_with(|| n.cmp(m))
            }
            (Some(c), Some(d)) => {
                (x.next(), y.next());
                // Letters and digits come after signs.
                c.is_alphanumeric().cmp(&d.is_alphanumeric()).then(c.cmp(&d))
            }
        };
        if r != Ordering::Equal {
            return r;
        }
    }
}

fn is_binary(b: &[u8]) -> bool {
    const HEADS: [&[u8]; 13] = [
        b"%PDF-", b"\x89PNG", b"\xff\xd8\xff", b"GIF8", b"II*\0", b"MM\0*", b"PK\x03\x04", b"\x1f\x8b", b"\xfd7zXZ\0", b"BZh", b"7z\xbc\xaf\x27\x1c", b"\x7fELF", b"\x28\xb5\x2f\xfd",
    ];
    b[..b.len().min(8192)].contains(&0) || HEADS.iter().any(|h| b.starts_with(h))
}

fn read(path: &str, from: u64, count: usize) -> io::Result<Vec<u8>> {
    let f = File::open(own(path))?;
    let (mut b, mut n) = (vec![0; count], 0);
    while n < count {
        match f.read_at(&mut b[n..], from + n as u64) {
            Ok(0) => break,
            Ok(m) => n += m,
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    b.truncate(n);
    Ok(b)
}

/// Up to the last line end, or at least to the end of a character.
fn whole(mut d: Vec<u8>, is_end: bool) -> Vec<u8> {
    if !is_end {
        let end = d.iter().rposition(|b| *b == b'\n').map_or_else(|| {
            let mut e = d.len();
            while e > 0 && e + 4 > d.len() && d[e - 1] & 0xc0 == 0x80 {
                e -= 1;
            }
            if e > 0 && d[e - 1] >= 0xc0 { e - 1 } else { d.len() }
        }, |n| n + 1);
        d.truncate(end);
    }
    d
}
fn lines(d: &[u8]) -> i64 {
    d.iter().filter(|b| **b == b'\n').count() as i64
}

fn text(d: Vec<u8>) -> (String, bool, Option<&'static str>) {
    let s = match String::from_utf8(d) {
        Ok(s) => s,
        Err(e) => return (String::from_utf8_lossy(e.as_bytes()).replace("\r\n", "\n"), false, Some("encoding")),
    };
    let (returns, pairs, ends) = (s.matches('\r').count(), s.matches("\r\n").count(), s.matches('\n').count());
    if returns != pairs || pairs > 0 && pairs != ends {
        return (s, false, Some("ends"));
    }
    let long = s.split('\n').any(|l| l.len() > LINE).then_some("long");
    (if pairs > 0 { s.replace("\r\n", "\n") } else { s }, pairs > 0, long)
}

fn large(disk: &Disk, path: &str, size: u64, p: Part) -> io::Result<Content> {
    let (mut at, mut first, mut d);
    if let Some(until) = p.until {
        let end = u64::try_from(until).ok().filter(|e| *e <= size).unwrap_or(size);
        at = end.saturating_sub(PART);
        d = disk.read(path, at, (end - at) as usize)?;
        first = (at == 0).then_some(1);
        // Only whole lines: what is before the first line end belongs to the part before.
        if at > 0 && let Some(n) = d.iter().position(|b| *b == b'\n').filter(|n| n + 1 < d.len()) {
            at += n as u64 + 1;
            d.drain(..=n);
        }
    } else {
        at = p.from.unwrap_or(0).max(0) as u64;
        first = (at == 0).then_some(1);
        d = disk.read(path, at, PART as usize)?;
        if at == 0 && is_binary(&d) {
            return Ok(Content::Binary);
        }
        let end = at + d.len() as u64 >= size;
        d = whole(d, end);
        if let Some(line) = p.line.filter(|_| p.from.is_none()) {
            let mut number = 1;
            while number + lines(&d) < line && at + (d.len() as u64) < size.min(FAR) {
                let then = at + d.len() as u64;
                let next = whole(disk.read(path, then, PART as usize)?, then + PART >= size);
                if next.is_empty() {
                    break;
                }
                number += lines(&d);
                (at, d) = (then, next);
            }
            first = Some(number);
        }
    }
    let to = at + d.len() as u64;
    Ok(Content::Text(Text { text: String::from_utf8_lossy(&d).replace("\r\n", "\n"), from: at, to, first, fixed: Some("big"), crlf: false }))
}

/// Another file in its place, with all that belongs to the old one; or into the old one, where that
/// would not be the same to others (§14.5a).
fn replace(path: &str, d: &[u8]) -> io::Result<()> {
    let place = own(path);
    let old = match fs::metadata(&place) {
        Ok(m) => m,
        Err(e) if e.kind() == ErrorKind::NotFound => return OpenOptions::new().write(true).create_new(true).mode(0o644).open(&place)?.write_all(d),
        Err(e) => return Err(e),
    };
    let within = || OpenOptions::new().write(true).truncate(true).open(&place)?.write_all(d);
    if !os::may_write(path) {
        return Err(ErrorKind::PermissionDenied.into());
    }
    let name: String = place.file_name().unwrap_or_default().to_string_lossy().chars().take(60).collect();
    let new = place.with_file_name(format!(".{name}.{}.carterm-tmp", sys::hex(&sys::random::<4>())));
    let made = OpenOptions::new().write(true).create_new(true).mode(0o600).open(&new);
    let Ok(mut f) = made.and_then(|f| if os::names(&place, &old) == 1 { Ok(f) } else { _ = fs::remove_file(&new); Err(ErrorKind::Other.into()) }) else { return within() };
    let gone = |r: io::Result<()>| r.inspect_err(|_| _ = fs::remove_file(&new));
    gone(f.write_all(d))?;
    // Windows has it open until then.
    drop(f);
    let same = os::inherit(path, &new) && fs::metadata(&new).is_ok_and(|m| os::rights(&m) == os::rights(&old));
    if !same {
        let _ = fs::remove_file(&new);
        return within();
    }
    gone(os::rename(&new, path))
}

/// Where a PDF of another machine is while it is looked at.
pub fn shown(drafts: &Path) -> PathBuf {
    drafts.with_file_name("shown")
}

fn put(o: &mut Map<String, Value>, more: Value) {
    if let Value::Object(m) = more {
        o.extend(m.into_iter().filter(|(_, v)| !v.is_null()));
    }
}

impl Files {
    pub fn absolute(&self, p: &str) -> String {
        resolve(p, Some(&self.home), &self.home).unwrap_or_else(|| plain(p))
    }

    // What is asked.

    /// `path`: None: the user's folder; also if it is not there and `or_home`. `place`: where the
    /// tab is that was asked about.
    pub fn folder(&self, path: Option<&str>, place: Option<&str>, or_home: bool, tag: Option<&str>) -> Value {
        let full = self.absolute(path.unwrap_or("~"));
        let mut r = Map::from_iter([("path".to_string(), Value::from(full.clone())), ("home".into(), self.home.clone().into())]);
        put(&mut r, json!({ "place": place, "host": self.host, "red": self.red.then_some(true) }));
        match self.list(&full) {
            Ok((items, all)) => {
                let drafts: Vec<Value> = self.drafts().iter().map(|d| { let mut m = Map::from_iter([("path".to_string(), Value::from(d.path.clone()))]); put(&mut m, json!({ "host": d.host, "at": d.at })); m.into() }).collect();
                let items = serde_json::to_value(items).expect("plain values");
                let now = hash(format!("{items}\0{full}\0{drafts:?}").as_bytes());
                if tag == Some(&now) {
                    put(&mut r, json!({ "same": true }));
                } else {
                    put(&mut r, json!({ "items": items, "drafts": (!drafts.is_empty()).then_some(drafts) }));
                }
                put(&mut r, json!({ "tag": now, "all": all }));
            }
            Err(e) if or_home && path.is_some() && why(&e) == "missing" => return self.folder(None, place, false, tag),
            Err(e) => put(&mut r, json!({ "why": why(&e) })),
        }
        Value::Object(r)
    }

    /// Folders first. Links are what they lead to.
    fn list(&self, path: &str) -> io::Result<(Vec<Item>, Option<usize>)> {
        let mut all: Vec<Item> = self.disk.list(path)?.into_iter().map(|(n, l)| Item { n, d: l.is_dir().then_some(true), s: (!l.is_dir()).then_some(l.size), m: l.modified, h: l.hidden.then_some(true) }).collect();
        all.sort_by(|a, b| b.d.cmp(&a.d).then_with(|| by_name(&a.n, &b.n)));
        let n = all.len();
        all.truncate(MOST);
        Ok((all, (n > MOST).then_some(n)))
    }

    /// Pages are asked for one by one: a file on another machine is here until another one is.
    fn page(&self, path: &str, tag: &str, size: u64, n: i64) -> Option<(Vec<[i64; 2]>, Vec<u8>)> {
        if !pdf::can() {
            return None;
        }
        if let Disk::Here = self.disk {
            return pdf::page(&own(path), n);
        }
        let dir = shown(&self.drafts);
        let own = dir.join(hash(format!("{}\0{path}\0{tag}", self.host.as_deref().unwrap_or("")).as_bytes()));
        if !own.exists() {
            let d = self.disk.read(path, 0, size as usize).ok()?;
            let _ = fs::remove_dir_all(&dir);
            fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir).ok()?;
            fs::write(&own, d).ok()?;
        }
        pdf::page(&own, n)
    }

    /// With the picture, if it is one.
    pub fn file(&self, path: &str, tag: Option<&str>, part: Part, too_large: &str) -> (Value, Option<Vec<u8>>) {
        let full = self.absolute(path);
        let mut r = Map::from_iter([("path".to_string(), Value::from(full.clone())), ("home".into(), self.home.clone().into())]);
        put(&mut r, json!({ "line": part.line, "host": self.host }));
        let mut picture = None;
        match self.look(&full, tag, part) {
            Err(e) => put(&mut r, json!({ "why": why(&e) })),
            Ok(f) => {
                put(&mut r, json!({ "size": f.size, "modified": f.modified, "tag": f.tag }));
                match f.content {
                    Content::Same => put(&mut r, json!({ "same": true })),
                    Content::Folder => put(&mut r, json!({ "kind": "folder" })),
                    Content::Binary => {
                        let kind = self.disk.read(&full, 0, 12).ok().and_then(|h| pictures::kind(&h));
                        let more = match kind {
                            None => json!({ "kind": "other" }),
                            Some(_) if f.size > PICTURE => json!({ "kind": "other", "why": too_large }),
                            Some(pictures::PDF) => {
                                let n = part.page.unwrap_or(1).max(1);
                                let page = self.page(&full, &f.tag, f.size, n);
                                let pages = page.as_ref().filter(|_| n == 1).map(|p| p.0.clone());
                                // The device sees what it can do with the file itself.
                                picture = page.map(|p| p.1).or_else(|| self.disk.read(&full, 0, f.size as usize).ok());
                                json!({ "kind": "pdf", "page": n, "pages": pages, "less": (!pdf::can()).then_some(true) })
                            }
                            Some(_) => {
                                picture = self.disk.read(&full, 0, f.size as usize).ok();
                                json!({ "kind": "picture" })
                            }
                        };
                        put(&mut r, more);
                    }
                    Content::Text(mut t) => {
                        if self.red {
                            t.fixed = Some("red");
                        }
                        let draft = if t.fixed.is_none() { self.draft_of(&full) } else { None };
                        put(&mut r, json!({ "kind": "text", "text": t.text, "from": t.from, "to": t.to, "first": t.first, "crlf": t.crlf.then_some(true), "fixed": t.fixed,
                            "draft": draft.map(|d| json!({ "text": d.text, "tag": d.tag, "at": d.at })) }));
                    }
                }
            }
        }
        (Value::Object(r), picture)
    }

    fn look(&self, path: &str, tag: Option<&str>, part: Part) -> io::Result<Found> {
        let m = self.disk.look(path)?;
        let (size, stamp) = (m.size, format!("{}.{}.{}", m.size, m.modified, m.nanos.unwrap_or(0)));
        let found = |content, hash: &str| Ok(Found { content, size, modified: m.modified, tag: format!("{stamp}-{hash}") });
        if m.is_dir() {
            return found(Content::Folder, "");
        }
        // To read from a pipe would wait for whoever writes to it.
        if !m.is_file() {
            return found(Content::Binary, "");
        }
        if let Some(h) = tag.and_then(|t| t.strip_prefix(&stamp)?.strip_prefix('-')) {
            return found(Content::Same, h);
        }
        if size > EDITABLE as u64 {
            return found(large(&self.disk, path, size, part)?, "");
        }
        let d = self.disk.read(path, 0, EDITABLE + 1)?;
        if is_binary(&d) {
            return found(Content::Binary, "");
        }
        let (h, to) = (hash(&d), d.len() as u64);
        let (text, crlf, mut fixed) = text(d);
        if fixed.is_none() && !self.red && !self.disk.may_write(path) {
            fixed = Some("denied");
        }
        found(Content::Text(Text { text, from: 0, to, first: Some(1), fixed, crlf }), &h)
    }

    /// `tag`: of the text that was changed. `over`: whatever is there now. Said twice, it is as if
    /// said once.
    pub fn save(&self, path: &str, text: &str, tag: &str, crlf: bool, over: bool) -> Value {
        let full = self.absolute(path);
        if self.red {
            return json!({ "ok": false, "why": "red" });
        }
        match self.write(&full, text, tag, crlf, over) {
            Ok(Ok(f)) => {
                self.keep(&full, None, "");
                json!({ "ok": true, "tag": f.tag, "size": f.size, "modified": f.modified })
            }
            // Changed since, and when; -1: it is gone.
            Ok(Err(at)) => json!({ "ok": false, "changed": at }),
            Err(e) => json!({ "ok": false, "why": why(&e) }),
        }
    }
    fn write(&self, path: &str, text: &str, tag: &str, crlf: bool, over: bool) -> io::Result<Result<Found, i64>> {
        let (known, d) = (tag.rsplit('-').next().unwrap_or(""), if crlf { text.replace('\n', "\r\n") } else { text.into() });
        if d.len() > 2 * EDITABLE {
            return Err(io::Error::other("big"));
        }
        match self.disk.look(path) {
            Ok(m) => {
                let real = self.disk.real(path)?;
                let now = if m.size <= 2 * EDITABLE as u64 { self.disk.read(&real, 0, 2 * EDITABLE + 1)? } else { vec![] };
                if now != d.as_bytes() {
                    if !over && hash(&now) != known {
                        return Ok(Err(m.modified));
                    }
                    self.disk.replace(&real, d.as_bytes())?;
                }
            }
            Err(e) if e.kind() == ErrorKind::NotFound && !over => return Ok(Err(-1)),
            Err(e) if e.kind() == ErrorKind::NotConnected => return Err(e),
            Err(_) => self.disk.replace(path, d.as_bytes())?,
        }
        self.look(path, None, Part::default()).map(Ok)
    }

    // Drafts.

    fn draft_file(&self, path: &str) -> PathBuf {
        self.drafts.join(hash(format!("{}\0{path}", self.host.as_deref().unwrap_or("")).as_bytes()) + ".json")
    }
    /// None: there is nothing to keep any more.
    pub fn keep(&self, path: &str, text: Option<&str>, tag: &str) {
        let path = self.absolute(path);
        if self.red {
            return;
        }
        let file = self.draft_file(&path);
        let Some(text) = text else {
            let _ = fs::remove_file(file);
            return;
        };
        let at = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64());
        let d = serde_json::to_vec(&Draft { host: self.host.clone(), path, text: text.into(), tag: tag.into(), at }).expect("plain values");
        let new = file.with_extension("new");
        let _ = fs::DirBuilder::new().recursive(true).mode(0o700).create(&self.drafts);
        let write = || OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?.write_all(&d);
        if write().is_ok() {
            let _ = fs::rename(new, file);
        }
    }
    fn draft_of(&self, path: &str) -> Option<Draft> {
        serde_json::from_slice(&fs::read(self.draft_file(path)).ok()?).ok()
    }
    /// The latest first. Those of a month ago are gone.
    fn drafts(&self) -> Vec<Draft> {
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64());
        let files = fs::read_dir(&self.drafts).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "json"));
        let mut all: Vec<Draft> = files.filter_map(|p| {
            let d: Draft = serde_json::from_slice(&fs::read(&p).ok()?).ok()?;
            if now - d.at > 30.0 * 86400.0 {
                let _ = fs::remove_file(p);
                return None;
            }
            Some(d)
        }).collect();
        all.sort_by(|a, b| b.at.total_cmp(&a.at));
        all
    }
}

/// With the same examples as `WebFilesTests` of the app.
#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::{PermissionsExt, symlink};

    struct Dir(String, Files);
    impl Dir {
        fn new() -> Dir {
            let d = std::env::temp_dir().join(format!("files-{}", sys::uuid()));
            fs::create_dir_all(&d).unwrap();
            let d = fs::canonicalize(d).unwrap().to_string_lossy().into_owned();
            Dir(d.clone(), Files { disk: Disk::Here, host: None, red: false, drafts: Path::new(&d).join("drafts"), home: d })
        }
        fn put(&self, name: &str, d: impl AsRef<[u8]>, mode: u32) {
            let p = format!("{}/{name}", self.0);
            fs::write(&p, d).unwrap();
            fs::set_permissions(p, fs::Permissions::from_mode(mode)).unwrap();
        }
        fn now(&self, name: &str) -> String {
            fs::read_to_string(format!("{}/{name}", self.0)).unwrap()
        }
        fn file(&self, p: &str) -> Value {
            self.part(p, Part::default())
        }
        fn part(&self, p: &str, part: Part) -> Value {
            self.1.file(p, None, part, "too large").0
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    /// Nobody is kept from anything as root.
    fn is_root() -> bool {
        // SAFETY: plain call.
        unsafe { libc::getuid() == 0 }
    }

    #[test]
    fn folders_come_first() {
        let d = Dir::new();
        for (n, s) in [("b10.txt", "x"), ("b9.txt", "xy"), ("说明 文档.md", "")] {
            d.put(n, s, 0o644);
        }
        ["z", "a"].iter().for_each(|n| fs::create_dir(format!("{}/{n}", d.0)).unwrap());
        symlink(format!("{}/a", d.0), format!("{}/current", d.0)).unwrap();
        symlink("/nowhere", format!("{}/broken", d.0)).unwrap();
        let l = d.1.folder(Some("~"), None, false, None);
        let of = |k: &str| l["items"].as_array().unwrap().iter().map(|i| i[k].clone()).collect::<Vec<_>>();
        assert_eq!(of("n"), ["a", "current", "z", "b9.txt", "b10.txt", "broken", "说明 文档.md"]);
        assert_eq!(of("d").iter().map(|d| d == true).collect::<Vec<_>>(), [true, true, true, false, false, false, false]);
        assert_eq!((&of("s")[3], &l["path"], &l["home"]), (&2.into(), &d.0.clone().into(), &d.0.clone().into()));
        assert_eq!(d.1.folder(Some("~"), None, false, l["tag"].as_str())["same"], true);
        assert_eq!(d.1.folder(Some("~/nothing"), None, false, None)["why"], "missing");
        assert_eq!(d.1.folder(Some("~/nothing"), Some("/x"), true, None)["path"], d.0);
        assert!(["A1", "a1", "a2", "a10", "a010b"].is_sorted_by(|a, b| by_name(a, b) == Ordering::Less));
    }

    #[test]
    fn text_as_it_is() {
        let d = Dir::new();
        for (n, s) in [("a.txt", "eins\n二\n"), ("dos.txt", "a\r\nb\r\n"), ("mixed.txt", "a\r\nb\n"), ("mac.txt", "a\rb"), ("bom.txt", "\u{feff}a\n"), ("empty", ""), ("long.txt", &"x".repeat(20_001))] {
            d.put(n, s, 0o644);
        }
        d.put("gbk.txt", [0xc4, 0xe3, 0x0a], 0o644);
        d.put("bin", [1, 0, 2], 0o644);
        d.put("a.png", b"\x89PNG\r\n\x1a\n\0", 0o644);
        d.put("fixed.txt", "a", 0o444);
        let a = d.file("~/a.txt");
        assert_eq!((&a["text"], &a["from"], &a["to"], &a["first"]), (&"eins\n二\n".into(), &0.into(), &9.into(), &1.into()));
        assert!(a.get("fixed").is_none() && a.get("crlf").is_none() && a.get("draft").is_none());
        assert_eq!(d.1.file("a.txt", a["tag"].as_str(), Part::default(), "").0["same"], true);
        let dos = d.file("dos.txt");
        assert_eq!((&dos["text"], &dos["crlf"]), (&"a\nb\n".into(), &true.into()));
        for (n, why) in [("mixed.txt", "ends"), ("mac.txt", "ends"), ("gbk.txt", "encoding"), ("long.txt", "long"), ("fixed.txt", "denied")] {
            assert!(d.file(n)["fixed"] == why || is_root() && why == "denied", "{n}");
        }
        assert!(d.file("bom.txt")["text"].as_str().unwrap().starts_with('\u{feff}') && d.file("empty")["text"] == "");
        assert_eq!([&d.file("bin")["kind"], &d.file("~")["kind"], &d.file("no")["why"]], ["other", "folder", "missing"]);
        let (p, b) = d.1.file("a.png", None, Part::default(), "");
        assert!(p["kind"] == "picture" && b.unwrap().len() == 9);
        // No PDF that anybody could draw: as it is, and no pages.
        fs::write(format!("{}/a.pdf", d.0), b"%PDF-1.4\n\0").unwrap();
        fs::write(format!("{}/a.heic", d.0), b"\0\0\0\x18ftypheic\0\0\0\0").unwrap();
        let (p, b) = d.1.file("a.pdf", None, Part::default(), "");
        assert!(p["kind"] == "pdf" && p.get("pages").is_none() && b.unwrap().len() == 10);
        assert!(d.file("a.heic")["kind"] == "picture");
    }

    #[test]
    fn a_large_file_in_parts() {
        let line = |n: usize| format!("{n} 第几行 {}\n", "x".repeat(n % 90));
        let (d, all) = (Dir::new(), (1..=60_000).map(line).collect::<String>());
        d.put("big.log", &all, 0o644);
        let get = |p: Part| {
            let t = d.part("big.log", p);
            assert_eq!(t["fixed"], "big");
            (t["text"].as_str().unwrap().to_string(), t["from"].as_i64().unwrap(), t["to"].as_i64().unwrap(), t["first"].as_i64())
        };
        let (mut got, _, mut to, first) = get(Part::default());
        assert_eq!(first, Some(1));
        while to < all.len() as i64 {
            let t = get(Part { from: Some(to), ..Part::default() });
            assert_eq!(t.1, to);
            got += &t.0;
            to = t.2;
        }
        assert!(got == all);
        // Its end, and backwards from there.
        let t = get(Part { until: Some(-1), ..Part::default() });
        assert!(t.2 == all.len() as i64 && t.3.is_none() && t.0.ends_with(&line(60_000)));
        let (mut got, mut from, mut first) = (t.0, t.1, t.3);
        while from > 0 {
            let t = get(Part { until: Some(from), ..Part::default() });
            assert_eq!(t.2, from);
            got = t.0 + &got;
            (from, first) = (t.1, t.3);
        }
        assert!(got == all && first == Some(1));
        // The part that has a line.
        let t = get(Part { line: Some(45_678), ..Part::default() });
        assert_eq!(t.0.split('\n').nth(45_678 - t.3.unwrap() as usize).unwrap().to_string() + "\n", line(45_678));
        // Without line ends it is cut between characters.
        d.put("one", "很".repeat(200_000), 0o644);
        let a = d.file("one");
        assert!(a["to"].as_u64().unwrap() % 3 == 0 && !a["text"].as_str().unwrap().contains('\u{fffd}'));
        assert_eq!(d.part("one", Part { until: Some(-1), ..Part::default() })["to"], 600_000);
    }

    #[test]
    fn saved_in_its_place() {
        let d = Dir::new();
        d.put("s.sh", "a\r\nb\r\n", 0o750);
        symlink(format!("{}/s.sh", d.0), format!("{}/link", d.0)).unwrap();
        let tag = |v: &Value| v["tag"].as_str().unwrap().to_string();
        let a = tag(&d.file("link"));
        let b = d.1.save("~/link", "a\nc\n", &a, true, false);
        assert!(b["ok"] == true && tag(&b) != a);
        assert_eq!(d.now("s.sh"), "a\r\nc\r\n");
        assert_eq!(fs::metadata(format!("{}/s.sh", d.0)).unwrap().mode() & 0o7777, 0o750);
        assert!(fs::symlink_metadata(format!("{}/link", d.0)).unwrap().is_symlink());
        // Said again, as after a lost connection.
        assert_eq!(d.1.save("~/link", "a\nc\n", &a, true, false)["ok"], true);
        // Somebody else was there, with a text as long and in the same second.
        d.put("s.sh", "x\r\ny\r\n", 0o750);
        assert!(d.1.save("~/link", "mine\n", &tag(&b), true, false)["changed"].as_i64().unwrap() > 0);
        assert_eq!(d.now("s.sh"), "x\r\ny\r\n");
        assert_eq!(d.1.save("~/link", "mine\n", &tag(&b), true, true)["ok"], true);
        assert_eq!(d.now("s.sh"), "mine\r\n");
        // Gone.
        fs::remove_file(format!("{}/s.sh", d.0)).unwrap();
        assert_eq!(d.1.save("s.sh", "mine\n", &tag(&b), false, false)["changed"], -1);
        assert_eq!(d.1.save("s.sh", "mine\n", &tag(&b), false, true)["ok"], true);
        assert_eq!(d.now("s.sh"), "mine\n");
        assert_eq!(d.1.save("s.sh", &"x".repeat(2 * EDITABLE + 1), "", false, true)["why"], "big");
        assert!(fs::read_dir(&d.0).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().contains("carterm-tmp")));
    }

    #[test]
    fn into_the_same_file_where_it_has_other_names() {
        let d = Dir::new();
        let p = |n: &str| format!("{}/{n}", d.0);
        d.put("one", "a", 0o644);
        fs::hard_link(p("one"), p("two")).unwrap();
        replace(&p("one"), b"b").unwrap();
        assert_eq!(d.now("two"), "b");
        // Its folder may not be written.
        fs::create_dir(p("shut")).unwrap();
        d.put("shut/f", "a", 0o644);
        fs::set_permissions(p("shut"), fs::Permissions::from_mode(0o555)).unwrap();
        replace(&p("shut/f"), b"b").unwrap();
        assert_eq!(d.now("shut/f"), "b");
        fs::set_permissions(p("shut"), fs::Permissions::from_mode(0o755)).unwrap();
        d.put("no", "a", 0o444);
        assert!(is_root() || why(&replace(&p("no"), b"b").unwrap_err()) == "denied" && d.now("no") == "a");
    }

    #[test]
    fn what_is_not_saved_yet() {
        let d = Dir::new();
        d.put("a.txt", "a\n", 0o644);
        let f = d.file("a.txt");
        let tag = f["tag"].as_str().unwrap();
        let before = d.1.folder(None, None, false, None);
        d.1.keep("~/a.txt", Some("a\nb\n"), tag);
        assert_eq!(d.file("a.txt")["draft"]["text"], "a\nb\n");
        assert_eq!(d.1.folder(None, None, false, before["tag"].as_str())["drafts"][0]["path"], format!("{}/a.txt", d.0));
        assert_eq!(fs::metadata(&d.1.drafts).unwrap().mode() & 0o777, 0o700);
        assert_eq!(d.1.save("a.txt", "a\nb\n", tag, false, false)["ok"], true);
        assert!(d.1.drafts().is_empty() && d.file("a.txt").get("draft").is_none());
        let old = serde_json::to_vec(&Draft { host: None, path: "/old".into(), text: String::new(), tag: String::new(), at: 1.0 }).unwrap();
        fs::write(d.1.draft_file("/old"), old).unwrap();
        assert!(d.1.drafts().is_empty() && !d.1.draft_file("/old").exists());
        assert_eq!(["~", "~/a/../b", "/a/./b/", "c", "/", "/../x"].map(|p| d.1.absolute(p)), [d.0.clone(), format!("{}/b", d.0), "/a/b".into(), format!("{}/c", d.0), "/".into(), "/x".into()]);
    }
}

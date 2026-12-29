//! tmux control mode: what the server says, line by line (TmuxProtocol.swift).
use std::fmt;

pub enum Event {
    Output(u64, Vec<u8>),
    Block { ok: bool, own: bool, lines: Vec<String> },
    Layout(i64, String, String),
    Windows,
    Renamed(i64, String),
    Pane(i64, i64),
    Window(i64),
    Session(i64, String),
    SessionRenamed(String),
    Paused(i64),
    Subscription(String, Option<i64>, String),
    Exit(Option<String>),
    Other(String),
}

#[derive(Default)]
pub struct Parser {
    partial: Vec<u8>,
    block: Option<Block>,
}
struct Block {
    number: String,
    own: bool,
    lines: Vec<String>,
}

impl Parser {
    pub fn feed(&mut self, mut bytes: &[u8]) -> Vec<Event> {
        let mut out = vec![];
        while let Some(i) = bytes.iter().position(|&b| b == b'\n') {
            self.partial.extend(&bytes[..i]);
            let line = std::mem::take(&mut self.partial);
            out.extend(self.line(line.strip_suffix(b"\r").unwrap_or(&line)));
            bytes = &bytes[i + 1..];
        }
        self.partial.extend(bytes);
        out
    }

    fn line(&mut self, raw: &[u8]) -> Option<Event> {
        if self.block.is_none() {
            if let Some(r) = raw.strip_prefix(b"%output %") {
                return output(r, false);
            }
            if let Some(r) = raw.strip_prefix(b"%extended-output %") {
                return output(r, true);
            }
        }
        let text = String::from_utf8_lossy(raw).into_owned();
        if let Some(b) = &mut self.block {
            // The end must name the same command: a captured screen may itself contain such a line.
            let ok = text.starts_with("%end ");
            if (ok || text.starts_with("%error ")) && text.split(' ').filter(|p| !p.is_empty()).nth(2) == Some(&b.number) {
                let b = self.block.take()?;
                return Some(Event::Block { ok, own: b.own, lines: b.lines });
            }
            b.lines.push(text);
            return None;
        }
        if !text.starts_with('%') {
            return (!text.is_empty()).then_some(Event::Other(text));
        }
        let parts: Vec<&str> = text.splitn(4, ' ').collect();
        if parts[0] == "%begin" && parts.len() >= 3 {
            let flags = parts.get(3).and_then(|f| f.parse::<i64>().ok()).unwrap_or(1);
            self.block = Some(Block { number: parts[2].into(), own: flags & 1 == 1, lines: vec![] });
            return None;
        }
        Some(notice(&text, &parts).unwrap_or_else(|| Event::Other(text.clone())))
    }
}

fn notice(text: &str, parts: &[&str]) -> Option<Event> {
    let id = |i: usize, sigil: char| parts.get(i)?.strip_prefix(sigil)?.parse::<i64>().ok();
    let third = || text.splitn(3, ' ').nth(2).unwrap_or("").to_string();
    Some(match parts[0] {
        "%layout-change" => {
            let (w, layout) = (id(1, '@')?, parts.get(2)?);
            let visible = parts.get(3).map_or(*layout, |r| r.split(' ').next().unwrap_or(""));
            Event::Layout(w, layout.to_string(), visible.into())
        }
        "%window-add" | "%window-close" | "%unlinked-window-add" | "%unlinked-window-close" => Event::Windows,
        "%window-renamed" | "%unlinked-window-renamed" => Event::Renamed(id(1, '@')?, third()),
        "%window-pane-changed" => Event::Pane(id(1, '@')?, id(2, '%')?),
        "%session-window-changed" => Event::Window(id(2, '@')?),
        "%session-changed" => Event::Session(id(1, '$')?, third()),
        "%session-renamed" => Event::SessionRenamed(text.strip_prefix("%session-renamed ").unwrap_or("").into()),
        "%pause" => Event::Paused(id(1, '%')?),
        "%subscription-changed" => {
            let (head, value) = text.split_once(" : ")?;
            let head: Vec<&str> = head.split(' ').filter(|p| !p.is_empty()).collect();
            let pane = head.last().and_then(|p| p.strip_prefix('%')?.parse().ok());
            Event::Subscription(head.get(1).unwrap_or(&"").to_string(), pane, value.into())
        }
        "%exit" => Event::Exit(text.strip_prefix("%exit ").map(Into::into)),
        _ => return None,
    })
}

/// `<pane> <data>`, or with pause-after `<pane> <age> … : <data>`.
fn output(r: &[u8], extended: bool) -> Option<Event> {
    let n = r.iter().position(|b| !b.is_ascii_digit())?;
    let pane = std::str::from_utf8(&r[..n]).ok()?.parse().ok()?;
    let mut data = r[n..].strip_prefix(b" ")?;
    if extended {
        data = &data[data.windows(3).position(|w| w == b" : ")? + 3..];
    }
    Some(Event::Output(pane, unescape(data)))
}

/// `\ooo` back to the byte; everything else as it is.
fn unescape(mut r: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(r.len());
    while let Some((&b, rest)) = r.split_first() {
        r = match rest {
            [x @ b'0'..=b'7', y @ b'0'..=b'7', z @ b'0'..=b'7', rest @ ..] if b == b'\\' => {
                out.push((x - b'0') << 6 | (y - b'0') << 3 | (z - b'0'));
                rest
            }
            _ => {
                out.push(b);
                rest
            }
        }
    }
    out
}

impl fmt::Display for Event {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        fn h(b: &[u8]) -> String {
            if b.is_empty() { "-".into() } else { b.iter().map(|b| format!("{b:02x}")).collect() }
        }
        let s = |s: &String| h(s.as_bytes());
        match self {
            Event::Output(p, d) => write!(f, "output {p} {}", h(d)),
            Event::Block { ok, own, lines } => {
                write!(f, "block {} {} {}", if *ok { "ok" } else { "error" }, if *own { "own" } else { "other" }, lines.len())?;
                lines.iter().try_for_each(|l| write!(f, " {}", s(l)))
            }
            Event::Layout(w, l, v) => write!(f, "layout {w} {} {}", s(l), s(v)),
            Event::Windows => write!(f, "windows"),
            Event::Renamed(w, n) => write!(f, "renamed {w} {}", s(n)),
            Event::Pane(w, p) => write!(f, "pane {w} {p}"),
            Event::Window(w) => write!(f, "window {w}"),
            Event::Session(i, n) => write!(f, "session {i} {}", s(n)),
            Event::SessionRenamed(n) => write!(f, "session-renamed {}", s(n)),
            Event::Paused(p) => write!(f, "paused {p}"),
            Event::Subscription(n, p, v) => write!(f, "subscription {} {} {}", s(n), p.map_or("-".into(), |p| p.to_string()), s(v)),
            Event::Exit(None) => write!(f, "exit"),
            Event::Exit(Some(r)) => write!(f, "exit {}", s(r)),
            Event::Other(t) => write!(f, "other {}", s(t)),
        }
    }
}

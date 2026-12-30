//! Sessions over the connection of an ssh that is there already, without another ssh for each:
//! by its own way for that (OpenSSH's PROTOCOL.mux, "proxy mode"), and in it the messages of
//! RFC 4254. No secrets here: those are ssh's.
use crate::os::readable;
use crate::wire::Size;
use std::io::{self, BufReader, Read, Write};
use std::net::{Shutdown, TcpStream};
use std::os::windows::io::AsRawSocket;
use std::path::Path;
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

pub enum What<'a> {
    Shell,
    Exec(&'a str),
    Subsystem(&'a str),
    /// A program that listens, seen from there.
    To(&'a str, u16),
}
/// What comes from there.
pub enum Piece {
    Out(Vec<u8>),
    Error(Vec<u8>),
    Over,
}

/// As much may be on its way to us.
const WINDOW: u32 = 2 << 20;
const PACKET: usize = 32 << 10;
const OPEN: u8 = 90;
const OPENED: u8 = 91;
const REFUSED: u8 = 92;
const MORE: u8 = 93;
const DATA: u8 = 94;
const EXTENDED: u8 = 95;
const EOF: u8 = 96;
const CLOSE: u8 = 97;
const REQUEST: u8 = 98;
const FAILURE: u8 = 100;

fn text(b: &mut Vec<u8>, s: &[u8]) {
    b.extend((s.len() as u32).to_be_bytes());
    b.extend(s);
}
fn number(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?))
}
fn bytes(b: &[u8], at: usize) -> Option<&[u8]> {
    b.get(at + 4..)?.get(..number(b, at)? as usize)
}
fn wrong(s: &str) -> io::Error {
    io::Error::other(s.to_string())
}
fn send(mut s: &TcpStream, b: &[u8]) -> io::Result<()> {
    s.write_all(&[&(b.len() as u32).to_be_bytes()[..], b].concat())
}
fn next(s: &mut impl Read) -> io::Result<Vec<u8>> {
    let mut n = [0; 4];
    s.read_exact(&mut n)?;
    let n = u32::from_be_bytes(n) as usize;
    if n > 1 << 20 {
        return Err(wrong("too long"));
    }
    let mut b = vec![0; n];
    s.read_exact(&mut b)?;
    Ok(b)
}

/// To ssh's socket. Cygwin has a file for each, with a port of this computer's and a secret:
/// whoever may read it knows both.
fn connect(file: &Path) -> io::Result<TcpStream> {
    let t = String::from_utf8_lossy(&std::fs::read(file)?).into_owned();
    let of = |t: &str| {
        let (port, rest) = t.strip_prefix("!<socket >")?.split_once(' ')?;
        let secret: Vec<u8> = rest.strip_prefix("s ")?.trim_end_matches(['\0', ' ']).split('-').filter_map(|h| u32::from_str_radix(h, 16).ok()).flat_map(u32::to_le_bytes).collect();
        Some((port.parse::<u16>().ok()?, <[u8; 16]>::try_from(secret).ok()?))
    };
    let (port, secret) = of(&t).ok_or_else(|| wrong("no socket of ssh's"))?;
    let s = TcpStream::connect(("127.0.0.1", port))?;
    s.set_nodelay(true)?;
    s.set_read_timeout(Some(Duration::from_secs(5)))?;
    let mut back = [0; 16];
    (&s).write_all(&secret)?;
    (&s).read_exact(&mut back)?;
    if back != secret {
        return Err(wrong("another secret"));
    }
    // Who is there: a process, a user, a group.
    let mut who = [0; 12];
    who[..4].copy_from_slice(&std::process::id().to_le_bytes());
    (&s).write_all(&who)?;
    (&s).read_exact(&mut who)?;
    // Both say which version they are, and that it is to be this way.
    send(&s, &[1u32.to_be_bytes(), 4u32.to_be_bytes()].concat())?;
    next(&mut &s)?;
    send(&s, &[0x1000_000fu32.to_be_bytes(), 0u32.to_be_bytes()].concat())?;
    if number(&next(&mut &s)?, 0) != Some(0x8000_000f) {
        return Err(wrong("ssh does not take it"));
    }
    s.set_read_timeout(None)?;
    Ok(s)
}
/// Whether that connection is there.
pub fn is_there(file: &Path) -> bool {
    connect(file).is_ok()
}

struct From {
    s: BufReader<TcpStream>,
    /// Data that was not taken yet.
    has: Vec<u8>,
    at: usize,
    /// How much was taken since they were last told.
    taken: u32,
    over: bool,
}
pub struct Session {
    out: Mutex<TcpStream>,
    from: Mutex<From>,
    /// What it is called there.
    its: u32,
    /// How much may still go there.
    room: Mutex<usize>,
    more: Condvar,
    status: Mutex<Option<i32>>,
}

impl Session {
    /// `tty`: with a terminal, as large as that, of that kind.
    pub fn open(control: &Path, what: What, tty: Option<(Size, &str)>, env: &[(&str, &str)]) -> io::Result<Session> {
        let s = connect(control)?;
        let mut b = vec![0, OPEN];
        text(&mut b, if let What::To(..) = what { b"direct-tcpip" } else { b"session" });
        for n in [0, WINDOW, PACKET as u32] {
            b.extend(n.to_be_bytes());
        }
        if let What::To(host, port) = what {
            text(&mut b, host.as_bytes());
            b.extend((port as u32).to_be_bytes());
            text(&mut b, b"127.0.0.1");
            b.extend([0; 4]);
        }
        send(&s, &b)?;
        let mut from = BufReader::with_capacity(256 << 10, s.try_clone()?);
        let (its, room) = loop {
            let b = next(&mut from)?;
            match b.get(1) {
                Some(&OPENED) => break (number(&b, 6), number(&b, 10)),
                Some(&REFUSED) => return Err(wrong(&String::from_utf8_lossy(bytes(&b, 10).unwrap_or(b"refused")))),
                _ => {}
            }
        };
        let (its, room) = its.zip(room).ok_or(io::ErrorKind::InvalidData)?;
        let from = From { s: from, has: vec![], at: 0, taken: 0, over: false };
        let me = Session { out: s.into(), from: from.into(), its, room: Mutex::new(room as usize), more: Condvar::new(), status: Mutex::default() };
        for (k, v) in env {
            let mut b = vec![];
            text(&mut b, k.as_bytes());
            text(&mut b, v.as_bytes());
            me.ask("env", &b, false)?;
        }
        if let Some((z, kind)) = tty {
            let mut b = vec![];
            text(&mut b, kind.as_bytes());
            b.extend(four(z));
            text(&mut b, &[0]);
            me.ask("pty-req", &b, false)?;
        }
        let mut b = vec![];
        match what {
            What::Shell => me.ask("shell", &b, true)?,
            What::Exec(c) => {
                text(&mut b, c.as_bytes());
                me.ask("exec", &b, true)?;
            }
            What::Subsystem(n) => {
                text(&mut b, n.as_bytes());
                me.ask("subsystem", &b, true)?;
            }
            What::To(..) => {}
        }
        Ok(me)
    }
    fn say(&self, kind: u8, rest: &[u8]) -> io::Result<()> {
        send(&self.out.lock().unwrap(), &[&[0, kind][..], &self.its.to_be_bytes(), rest].concat())
    }
    fn ask(&self, what: &str, rest: &[u8], waits: bool) -> io::Result<()> {
        let mut b = vec![];
        text(&mut b, what.as_bytes());
        b.push(waits as u8);
        b.extend(rest);
        self.say(REQUEST, &b)
    }
    pub fn resize(&self, z: Size) {
        let _ = self.ask("window-change", &four(z), false);
    }

    /// The next that there is within so many milliseconds (-1: however long).
    fn piece(&self, f: &mut From, ms: i32) -> Option<Piece> {
        let until = Instant::now() + Duration::from_millis(ms.max(0) as u64);
        loop {
            if f.over {
                return Some(Piece::Over);
            }
            let left = if ms < 0 { -1 } else { until.saturating_duration_since(Instant::now()).as_millis() as i32 };
            if f.s.buffer().is_empty() && !readable(f.s.get_ref().as_raw_socket(), left) {
                return None;
            }
            let Ok(b) = next(&mut f.s) else {
                f.over = true;
                self.more.notify_all();
                continue;
            };
            match b.get(1).copied().unwrap_or(0) {
                MORE => {
                    *self.room.lock().unwrap() += number(&b, 6).unwrap_or(0) as usize;
                    self.more.notify_all();
                }
                DATA => return Some(Piece::Out(bytes(&b, 6).unwrap_or_default().into())),
                EXTENDED => return Some(Piece::Error(bytes(&b, 10).unwrap_or_default().into())),
                REQUEST => {
                    let what = bytes(&b, 6).unwrap_or_default();
                    // Behind it: whether they wait for an answer, which these never do.
                    let at = 11 + what.len();
                    match what {
                        b"exit-status" => *self.status.lock().unwrap() = number(&b, at).map(|n| n as i32),
                        b"exit-signal" => *self.status.lock().unwrap() = Some(128),
                        _ => {}
                    }
                }
                FAILURE => {
                    self.status.lock().unwrap().get_or_insert(1);
                    f.over = true;
                }
                CLOSE => {
                    let _ = self.say(CLOSE, &[]);
                    self.status.lock().unwrap().get_or_insert(0);
                    f.over = true;
                    self.more.notify_all();
                }
                _ => {}
            }
        }
    }
    /// They may send more, once half of it is used: told for each piece, a letter that is typed
    /// waits for that to arrive.
    fn took(&self, f: &mut From, n: usize) {
        f.taken += n as u32;
        if f.taken > WINDOW / 2 {
            let _ = self.say(MORE, &std::mem::take(&mut f.taken).to_be_bytes());
        }
    }
    pub fn next(&self) -> Piece {
        let mut f = self.from.lock().unwrap();
        let p = self.piece(&mut f, -1).unwrap_or(Piece::Over);
        if let Piece::Out(b) | Piece::Error(b) = &p {
            self.took(&mut f, b.len());
        }
        p
    }
    /// Something to show, or the end.
    pub fn prints(&self, ms: i32) -> bool {
        let mut f = self.from.lock().unwrap();
        while f.at == f.has.len() {
            match self.piece(&mut f, ms) {
                None => return false,
                Some(Piece::Over) => return true,
                Some(Piece::Out(b) | Piece::Error(b)) => {
                    self.took(&mut f, b.len());
                    (f.has, f.at) = (b, 0);
                }
            }
        }
        true
    }
    pub fn read(&self, b: &mut [u8]) -> usize {
        self.prints(-1);
        let mut f = self.from.lock().unwrap();
        let n = b.len().min(f.has.len() - f.at);
        b[..n].copy_from_slice(&f.has[f.at..f.at + n]);
        f.at += n;
        n
    }
    /// All of it, if there is room for it within so many milliseconds (-1: however long).
    pub fn write(&self, mut b: &[u8], ms: i32) -> bool {
        while !b.is_empty() {
            let mut room = self.room.lock().unwrap();
            while *room == 0 {
                if ms < 0 {
                    room = self.more.wait(room).unwrap();
                } else {
                    let (r, late) = self.more.wait_timeout(room, Duration::from_millis(ms as u64)).unwrap();
                    room = r;
                    if late.timed_out() && *room == 0 {
                        return false;
                    }
                }
                if self.status.lock().unwrap().is_some() {
                    return false;
                }
            }
            let n = b.len().min(*room).min(PACKET);
            *room -= n;
            drop(room);
            let mut p = vec![];
            text(&mut p, &b[..n]);
            if self.say(DATA, &p).is_err() {
                return false;
            }
            b = &b[n..];
        }
        true
    }
    /// Nothing more comes from us.
    pub fn said(&self) {
        let _ = self.say(EOF, &[]);
    }
    pub fn close(&self) {
        let _ = self.say(CLOSE, &[]);
        let _ = self.out.lock().unwrap().shutdown(Shutdown::Write);
    }
    /// How it ended there; None: the connection was lost.
    pub fn status(&self) -> Option<i32> {
        *self.status.lock().unwrap()
    }
}
fn four(z: Size) -> Vec<u8> {
    [z.cols as u32, z.rows as u32, z.width, z.height].into_iter().flat_map(u32::to_be_bytes).collect()
}

//! Sessions over the connection of an ssh that is there already, without another ssh for each:
//! by its own way for that (OpenSSH's PROTOCOL.mux, "proxy mode"), and in it the messages of
//! RFC 4254. No secrets here: those are ssh's.
use crate::os;
use crate::sys::hex;
use crate::win::{Socket, WSADuplicateSocketW, WSASocketW};
use crate::wire::Size;
use serde::{Deserialize, Serialize};
use std::io::{self, Read, Write};
use std::mem::zeroed;
use std::net::{Shutdown, TcpStream};
use std::os::windows::io::{AsRawSocket, FromRawSocket};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Condvar, Mutex, RwLock, RwLockWriteGuard};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Clone, Copy)]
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
    /// That was all it says; it may still listen.
    Last,
    Over,
}

/// Whoever says something there has this for that long.
static SPEAKS: RwLock<()> = RwLock::new(());
/// Nobody is in the middle of a message, nor begins one, as long as somebody has it. None: an ssh
/// does not take what is said to it.
pub fn quiet() -> Option<RwLockWriteGuard<'static, ()>> {
    (0..1500).find_map(|_| SPEAKS.try_write().ok().or_else(|| { thread::sleep(Duration::from_millis(2)); None }))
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

fn unhex(s: &str) -> Option<Vec<u8>> {
    (0..s.len() / 2).map(|i| u8::from_str_radix(s.get(2 * i..2 * i + 2)?, 16).ok()).collect()
}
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
pub fn next(s: &mut impl Read) -> io::Result<Vec<u8>> {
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

/// To a socket of Cygwin's. It has a file for each, with a port of this computer's and a secret:
/// whoever may read it knows both.
pub fn reach(file: &Path) -> io::Result<TcpStream> {
    let t = String::from_utf8_lossy(&std::fs::read(file)?).into_owned();
    let of = |t: &str| {
        let (port, rest) = t.strip_prefix("!<socket >")?.split_once(' ')?;
        let secret: Vec<u8> = rest.strip_prefix("s ")?.trim_end_matches(['\0', ' ']).split('-').filter_map(|h| u32::from_str_radix(h, 16).ok()).flat_map(u32::to_le_bytes).collect();
        Some((port.parse::<u16>().ok()?, <[u8; 16]>::try_from(secret).ok()?))
    };
    let (port, secret) = of(&t).ok_or_else(|| wrong("no socket"))?;
    // Not to be taken for a program there that nobody answers for (`Session::open`).
    let s = os::near(&([127, 0, 0, 1], port).into()).map_err(|_| io::ErrorKind::NotConnected)?;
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
    Ok(s)
}
/// To ssh's own.
fn connect(file: &Path) -> io::Result<TcpStream> {
    let s = reach(file)?;
    // Both say which version they are.
    send(&s, &[1u32.to_be_bytes(), 4u32.to_be_bytes()].concat())?;
    next(&mut &s)?;
    Ok(s)
}
/// It is to do that; what it answers.
fn order(s: &TcpStream, what: u32) -> io::Result<Option<u32>> {
    send(s, &[what.to_be_bytes(), 0u32.to_be_bytes()].concat())?;
    Ok(number(&next(&mut &*s)?, 0))
}
/// Whether that connection is there.
pub fn is_there(file: &Path) -> bool {
    connect(file).is_ok()
}
/// ssh goes, and all that goes over it.
pub fn end(file: &Path) {
    let _ = connect(file).and_then(|s| order(&s, 0x1000_0005));
}

struct From {
    s: TcpStream,
    /// As it came, and how much of that is done with.
    raw: Vec<u8>,
    done: usize,
    /// Data that was not taken yet.
    has: Vec<u8>,
    at: usize,
    /// How much was taken since they were last told.
    taken: u32,
    over: bool,
}
impl From {
    fn need(&mut self, n: usize) -> io::Result<()> {
        while self.raw.len() - self.done < n {
            if self.done > 0 {
                self.raw.drain(..self.done);
                self.done = 0;
            }
            let had = self.raw.len();
            self.raw.resize(had + n.max(128 << 10), 0);
            let r = self.s.read(&mut self.raw[had..]);
            self.raw.truncate(had + *r.as_ref().unwrap_or(&0));
            if r? == 0 {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
        }
        Ok(())
    }
    fn next(&mut self) -> io::Result<Vec<u8>> {
        self.need(4)?;
        let n = number(&self.raw, self.done).unwrap_or(0) as usize;
        if n > 1 << 20 {
            return Err(wrong("too long"));
        }
        self.need(4 + n)?;
        let b = self.raw[self.done + 4..self.done + 4 + n].to_vec();
        self.done += 4 + n;
        Ok(b)
    }
}
/// For another version of us.
#[derive(Serialize, Deserialize)]
pub struct Saved {
    socket: String,
    raw: String,
    has: String,
    its: u32,
    room: usize,
    taken: u32,
    status: Option<i32>,
    gone: bool,
}
pub struct Session {
    out: Mutex<TcpStream>,
    /// Nothing more goes there: it was closed, or the connection was lost.
    gone: AtomicBool,
    from: Mutex<From>,
    /// What it is called there.
    its: u32,
    /// How much may still go there.
    room: Mutex<usize>,
    more: Condvar,
    status: Mutex<Option<i32>>,
}

impl Session {
    /// `tty`: with a terminal, as large as that, of that kind. `agent`: its programs may use the
    /// keys here. `ConnectionRefused`: that machine does not want it, or nobody listens there.
    pub fn open(control: &Path, what: What, tty: Option<(Size, &str)>, env: &[(String, String)], agent: bool) -> io::Result<Session> {
        let s = connect(control)?;
        if order(&s, 0x1000_000f)? != Some(0x8000_000f) {
            return Err(wrong("ssh does not take it"));
        }
        s.set_read_timeout(None)?;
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
        let mut from = From { s: s.try_clone()?, raw: vec![], done: 0, has: vec![], at: 0, taken: 0, over: false };
        let (its, room) = loop {
            let b = from.next()?;
            match b.get(1) {
                Some(&OPENED) => break (number(&b, 6), number(&b, 10)),
                Some(&REFUSED) => return Err(io::Error::new(io::ErrorKind::ConnectionRefused, String::from_utf8_lossy(bytes(&b, 10).unwrap_or(b"refused")))),
                _ => {}
            }
        };
        let (its, room) = its.zip(room).ok_or(io::ErrorKind::InvalidData)?;
        let me = Session { out: s.into(), gone: false.into(), from: from.into(), its, room: Mutex::new(room as usize), more: Condvar::new(), status: Mutex::default() };
        if agent {
            me.ask("auth-agent-req@openssh.com", &[], false)?;
        }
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
    /// Closing is the last that is said. Whatever comes behind that would be about a session that
    /// they do not have, for which they end the whole connection; or about another one, that has
    /// its number by now.
    fn say(&self, kind: u8, rest: &[u8]) -> io::Result<()> {
        let _speaks = SPEAKS.read().unwrap();
        let out = self.out.lock().unwrap();
        if self.gone.load(SeqCst) {
            return Err(io::ErrorKind::BrokenPipe.into());
        }
        self.gone.store(kind == CLOSE, SeqCst);
        send(&out, &[&[0, kind][..], &self.its.to_be_bytes(), rest].concat())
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

    /// Whoever was reading has stopped. Behind `os::hold`.
    pub fn stops(&self) {
        drop(self.from.lock().unwrap());
    }
    /// Another version of us goes on with it, that process. Behind `stops` and `quiet`.
    pub fn given(&self, to: u32) -> io::Result<Saved> {
        let f = self.from.lock().unwrap();
        // SAFETY: room for it; the socket is open.
        let mut s: Socket = unsafe { zeroed() };
        if unsafe { WSADuplicateSocketW(f.s.as_raw_socket() as usize, to, &mut s) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(Saved { socket: hex(&s.0), raw: hex(&f.raw[f.done..]), has: hex(&f.has[f.at..]), its: self.its, room: *self.room.lock().unwrap(), taken: f.taken, status: self.status(), gone: self.gone.load(SeqCst) })
    }
    pub fn taken(s: Saved) -> io::Result<Session> {
        let of = |s: &str| unhex(s).ok_or(io::ErrorKind::InvalidData);
        let socket = Socket(of(&s.socket)?.try_into().map_err(|_| io::ErrorKind::InvalidData)?);
        // SAFETY: made for this process, which has it alone from here on.
        let t = unsafe {
            let t = WSASocketW(-1, -1, -1, &socket, 0, 1 | 0x80);
            if t == usize::MAX {
                return Err(io::Error::last_os_error());
            }
            TcpStream::from_raw_socket(t as _)
        };
        let from = From { s: t.try_clone()?, raw: of(&s.raw)?, done: 0, has: of(&s.has)?, at: 0, taken: s.taken, over: false };
        Ok(Session { out: t.into(), gone: s.gone.into(), from: from.into(), its: s.its, room: s.room.into(), more: Condvar::new(), status: s.status.into() })
    }

    /// The next that there is within so many milliseconds (-1: however long); None: not in time, or
    /// nobody is to read.
    fn piece(&self, f: &mut From, ms: i32) -> Option<Piece> {
        let until = Instant::now() + Duration::from_millis(ms.max(0) as u64);
        loop {
            if f.over {
                return Some(Piece::Over);
            }
            let left = if ms < 0 { -1 } else { until.saturating_duration_since(Instant::now()).as_millis() as i32 };
            if f.done == f.raw.len() && !os::readable_unless_held(f.s.as_raw_socket(), left) {
                return None;
            }
            let Ok(b) = f.next() else {
                self.gone.store(true, SeqCst);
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
                EOF => return Some(Piece::Last),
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
                kind @ (FAILURE | CLOSE) => {
                    let _ = self.say(CLOSE, &[]);
                    self.status.lock().unwrap().get_or_insert((kind == FAILURE) as i32);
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
        loop {
            let mut f = self.from.lock().unwrap();
            if let Some(p) = self.piece(&mut f, -1) {
                if let Piece::Out(b) | Piece::Error(b) = &p {
                    self.took(&mut f, b.len());
                }
                return p;
            }
            drop(f);
            os::while_held();
        }
    }
    /// Something to show, or the end.
    pub fn prints(&self, ms: i32) -> bool {
        let mut f = self.from.lock().unwrap();
        while f.at == f.has.len() {
            match self.piece(&mut f, ms) {
                None if ms < 0 => {
                    drop(f);
                    os::while_held();
                    f = self.from.lock().unwrap();
                }
                None => return false,
                Some(Piece::Last) => {}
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
                if self.gone.load(SeqCst) {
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    use std::path::PathBuf;
    use std::sync::Arc;

    /// ssh's side of one connection, once it is a session; its file.
    fn stand_in(then: impl FnOnce(TcpStream) + Send + 'static) -> (PathBuf, thread::JoinHandle<()>) {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let f = std::env::temp_dir().join(format!("carterm-mux-{}", hex(&crate::sys::random::<4>())));
        std::fs::write(&f, format!("!<socket >{} s 01020304-05060708-090A0B0C-0D0E0F10\0", l.local_addr().unwrap().port())).unwrap();
        (f, thread::spawn(move || {
            let (mut s, _) = l.accept().unwrap();
            let mut b = [0; 28];
            s.read_exact(&mut b[..16]).unwrap();
            assert_eq!(b[..5], [4, 3, 2, 1, 8]);
            s.write_all(&b[..16]).unwrap();
            s.read_exact(&mut b[16..]).unwrap();
            s.write_all(&b[16..]).unwrap();
            next(&mut s).unwrap();
            send(&s, &[0, 0, 0, 1, 0, 0, 0, 4]).unwrap();
            assert_eq!(next(&mut s).unwrap()[..4], [0x10, 0, 0, 0x0f]);
            send(&s, &[0x80, 0, 0, 0x0f, 0, 0, 0, 0]).unwrap();
            assert_eq!(next(&mut s).unwrap()[..2], [0, OPEN]);
            then(s);
        }))
    }
    fn opened(s: &TcpStream) {
        send(s, &[&[0, OPENED][..], &[0, 0, 0, 0], &[0, 0, 0, 7], &[0, 1, 0, 0], &[0, 0, 0x80, 0]].concat()).unwrap();
    }
    fn to_us(s: &TcpStream, kind: u8, rest: &[u8]) {
        send(s, &[&[0, kind, 0, 0, 0, 0][..], rest].concat()).unwrap();
    }
    fn all(s: &mut TcpStream) -> Vec<u8> {
        std::iter::from_fn(|| next(s).ok()).map(|b| { assert_eq!(b[2..6], [0, 0, 0, 7]); b[1] }).collect()
    }
    fn program(f: &Path) -> io::Result<Session> {
        Session::open(f, What::To("localhost", 80), None, &[], false)
    }

    #[test]
    fn closing_is_the_last_that_is_said() {
        // They close, as when a program is done.
        let (f, there) = stand_in(|mut s| {
            opened(&s);
            to_us(&s, DATA, &[0, 0, 0, 2, b'h', b'i']);
            to_us(&s, EOF, &[]);
            to_us(&s, CLOSE, &[]);
            assert_eq!(all(&mut s), [DATA, CLOSE]);
        });
        let s = program(&f).unwrap();
        assert!(s.write(b"GET", -1));
        assert!(matches!(s.next(), Piece::Out(b) if b == b"hi"));
        assert!(matches!((s.next(), s.next()), (Piece::Last, Piece::Over)));
        // The owner does not know that yet.
        s.said();
        assert!(!s.write(b"more", -1));
        s.close();
        there.join().unwrap();
        // We do, and they answer that.
        let (f2, there) = stand_in(|mut s| {
            opened(&s);
            let _ = next(&mut s).unwrap();
            to_us(&s, CLOSE, &[]);
            assert_eq!(all(&mut s), [0u8; 0]);
        });
        let s = program(&f2).unwrap();
        s.close();
        assert!(matches!(s.next(), Piece::Over));
        s.close();
        there.join().unwrap();
        [f, f2].iter().for_each(|f| std::fs::remove_file(f).unwrap());
    }
    #[test]
    fn why_there_is_none() {
        let kind = |f: &Path| program(f).err().unwrap().kind();
        let (f, there) = stand_in(|s| to_us(&s, REFUSED, &[&[0, 0, 0, 2, 0, 0, 0, 6][..], b"refuse", &[0; 4]].concat()));
        assert_eq!(kind(&f), io::ErrorKind::ConnectionRefused);
        there.join().unwrap();
        // ssh has gone; its file has not.
        let t = Instant::now();
        assert_eq!((kind(&f), t.elapsed() < Duration::from_secs(1)), (io::ErrorKind::NotConnected, true));
        std::fs::remove_file(&f).unwrap();
        assert_eq!(kind(&f), io::ErrorKind::NotFound);
    }
    #[test]
    fn a_full_one_and_the_next() {
        let refuses = || stand_in(|s| to_us(&s, REFUSED, &[&[0, 0, 0, 2, 0, 0, 0, 4][..], b"full", &[0; 4]].concat()));
        let shell = |f: &Path| Session::open(f, What::Shell, None, &[], false);
        let all = [refuses(), stand_in(|s| opened(&s)), refuses()];
        let (n, _) = crate::ssh::over_one(|n| Ok((all[n].0.clone(), n, n > 0)), shell).unwrap();
        assert_eq!(n, 1);
        let why = crate::ssh::over_one(|n| Ok((all[n + 2].0.clone(), n, true)), shell).err().unwrap();
        assert_eq!(why.to_string(), "full");
        for (f, there) in all {
            there.join().unwrap();
            std::fs::remove_file(f).unwrap();
        }
    }
    #[test]
    fn whoever_waits_to_write_hears_that_it_is_lost() {
        let (f, there) = stand_in(|mut s| {
            opened(&s);
            // As much as there was room for.
            let n: usize = (0..2).map(|_| next(&mut s).unwrap().len() - 10).sum();
            assert_eq!(n, 65536);
        });
        let s = Arc::new(program(&f).unwrap());
        let up = s.clone();
        let writes = thread::spawn(move || up.write(&[0; 100_000], -1));
        assert!(matches!(s.next(), Piece::Over));
        assert_eq!((writes.join().unwrap(), s.status()), (false, None));
        there.join().unwrap();
        std::fs::remove_file(&f).unwrap();
    }
}

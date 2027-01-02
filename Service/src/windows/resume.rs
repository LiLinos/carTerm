//! Another version takes over (technical-design.md §23.6, §23.13); `resume.rs` is that for the other
//! systems. Windows lets no process go on as another program: that one is started beside this, gets
//! all that the terminals are made of, and says so; then this one goes, and nothing has ended. If it
//! does not say so, this one goes on.
use crate::core::Core;
use crate::os::{self, log};
use crate::pty::{self, Pty, Reading};
use crate::status::Board;
use crate::term::{Away, GATE, Now, Service, Term};
use crate::win::*;
use crate::wire::{Look, Size};
use crate::{mux, sys};
use serde::{Deserialize, Serialize};
use std::convert::Infallible;
use std::fs::OpenOptions;
use std::io::{self, Read, Write};
use std::path::Path;
use std::ptr::null;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

/// The next version reads this: fields that are added need a default.
#[derive(Serialize, Deserialize)]
struct Saved {
    id: String,
    host: Option<String>,
    /// None: it has ended.
    pty: Option<pty::Saved>,
    started: u64,
    size: Size,
    end: u64,
    away: Option<Away>,
    ended: Option<(i32, u64)>,
    closed: bool,
    look: Look,
    board: Board,
    #[serde(default)]
    answered: u64,
    #[serde(default)]
    given_name: Option<String>,
    #[serde(default)]
    loose: bool,
    /// Lengths of what follows, one terminal after the other.
    kept: usize,
    picture: usize,
}

const LONG: Duration = Duration::from_secs(10);
fn place(name: &str) -> String {
    format!(r"\\.\pipe\carterm-next-{name}")
}

/// Returns only when it did not work: all is as before then.
pub fn become_version(path: &str, all: &Service) -> io::Error {
    let r = go(path, all);
    os::hold(false);
    r.err().unwrap_or(io::ErrorKind::Other.into())
}
fn go(path: &str, all: &Service) -> io::Result<Infallible> {
    let name = sys::hex(&sys::random::<16>());
    // SAFETY: the name ends with a zero. The first of that name, both ways, and nobody from another
    // computer gets there.
    let line = Own::new(unsafe { CreateNamedPipeW(wide(&place(&name)).as_ptr(), 3 | 0x4000_0000 | 0x0008_0000, 8, 1, 64 << 10, 64 << 10, 0, null()) }).ok_or_else(io::Error::last_os_error)?;
    let (to, pid) = os::set_free(Path::new(path), &["--resume".into(), name])?;
    let r = give(line, &to, pid, all);
    // SAFETY: plain call; it is open, and ours.
    unsafe { TerminateProcess(to.0, 1) };
    r
}
fn give(line: Own, to: &Own, pid: u32, all: &Service) -> io::Result<Infallible> {
    // Until it is there to listen, which takes longest: all goes on meanwhile.
    let until = Instant::now() + 3 * LONG;
    while !pty::write(&line, &[1], 0) {
        if Instant::now() > until || os::has_ended(to) {
            return Err(io::Error::other("the other version does not start"));
        }
        thread::sleep(Duration::from_millis(5));
    }
    let _gate = GATE.write().unwrap();
    let terms = all.all();
    let mut nows: Vec<_> = terms.iter().map(|t| t.now.lock().unwrap()).collect();
    os::hold(true);
    terms.iter().for_each(|t| t.pty.stops());
    let _quiet = mux::quiet().ok_or_else(|| io::Error::other("an ssh does not take what is said to it"))?;
    let (mut list, mut rest) = (vec![], vec![]);
    for (t, now) in terms.iter().zip(&mut nows) {
        let picture = now.whole();
        list.push(Saved {
            id: t.id.clone(),
            host: t.host.clone(),
            pty: if now.ended.is_none() { Some(t.pty.given(to.0, pid)?) } else { None },
            started: t.started,
            size: now.size,
            end: now.end,
            away: now.away.clone(),
            ended: now.ended,
            closed: now.closed,
            look: now.core.looks().clone(),
            board: now.core.news().board.clone(),
            answered: now.answered,
            given_name: now.given_name.clone(),
            loose: now.loose,
            kept: now.kept.len(),
            picture: picture.len(),
        });
        rest.extend_from_slice(now.kept.make_contiguous());
        rest.extend(picture);
    }
    let head = serde_json::to_vec(&list)?;
    let long = [head.len() as u64, rest.len() as u64].map(u64::to_be_bytes).concat();
    if !pty::write(&line, &[long, head, rest].concat(), LONG.as_millis() as u32) {
        return Err(io::Error::other("the other version does not listen"));
    }
    let (mut r, until) = (Reading::new(line, &[])?, Instant::now() + LONG);
    while !r.has_come() {
        if Instant::now() > until || os::has_ended(to) {
            return Err(io::Error::other("the other version does not answer"));
        }
        thread::sleep(Duration::from_millis(2));
    }
    // It waits for our end: nothing is there twice.
    std::process::exit(0)
}

/// What the version before has given us.
static GIVEN: Mutex<Option<(Vec<Saved>, Vec<u8>)>> = Mutex::new(None);
/// Before anything of ours is there: it ends once it knows that we have all.
pub fn take(name: &str) -> io::Result<()> {
    let mut s = OpenOptions::new().read(true).write(true).open(place(name))?;
    let mut n = [0; 17];
    s.read_exact(&mut n)?;
    let [head, rest] = [1, 9].map(|i| u64::from_be_bytes(n[i..i + 8].try_into().expect("eight")) as usize);
    let (mut h, mut r) = (vec![0; head], vec![0; rest]);
    s.read_exact(&mut h)?;
    s.read_exact(&mut r)?;
    *GIVEN.lock().unwrap() = Some((serde_json::from_slice(&h)?, r));
    s.write_all(&[1])
}
pub fn restore(all: &Arc<Service>) {
    let Some((list, rest)) = GIVEN.lock().unwrap().take() else { return };
    let mut rest = &rest[..];
    for s in list {
        let mut core = Core::new(s.size);
        core.look(s.look);
        core.write(&rest[s.kept..s.kept + s.picture]);
        core.answers();
        core.news().board = s.board;
        let mut now = Now::new(core, s.size);
        now.kept.extend(&rest[..s.kept]);
        rest = &rest[s.kept + s.picture..];
        (now.end, now.answered, now.away, now.ended, now.closed) = (s.end, s.answered, s.away, s.ended, s.closed);
        now.given_name = s.given_name;
        now.loose = s.loose;
        let pty = match Pty::taken(s.pty.unwrap_or_default()) {
            Ok(p) => p,
            Err(e) => {
                log(&format!("a terminal is lost: {e}"), true);
                continue;
            }
        };
        let t = Term::new(s.id, s.host, pty, s.started, now);
        all.add(&t);
        if s.ended.is_none() {
            if s.closed {
                t.kill();
            }
            t.begin(all);
        }
    }
}

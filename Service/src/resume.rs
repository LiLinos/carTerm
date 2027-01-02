//! This process goes on as another version of itself (technical-design.md §23.6): the same
//! number, the same children and descriptors; what it knows goes along in memory without a name.
use crate::core::Core;
use crate::marks::Marks;
use crate::os::memory;
use crate::pty::Pty;
use crate::status::Board;
use crate::term::{Away, GATE, Now, Service, Term};
use crate::wire::{Look, Size};
use serde::{Deserialize, Serialize};
use std::ffi::CString;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::sync::Arc;

/// The next version reads this: fields that are added need a default.
#[derive(Serialize, Deserialize)]
struct Saved {
    id: String,
    #[serde(default)]
    host: Option<String>,
    master: RawFd,
    pid: i32,
    child: bool,
    started: u64,
    size: Size,
    end: u64,
    away: Option<Away>,
    ended: Option<(i32, u64)>,
    closed: bool,
    look: Look,
    #[serde(default)]
    board: Board,
    #[serde(default)]
    answered: u64,
    #[serde(default)]
    marks: Option<Marks>,
    #[serde(default)]
    given_name: Option<String>,
    #[serde(default)]
    loose: bool,
    /// Lengths of what follows, one terminal after the other.
    kept: usize,
    picture: usize,
}

fn keep_open(fd: RawFd, on: bool) {
    // SAFETY: plain call.
    unsafe { libc::fcntl(fd, libc::F_SETFD, if on { 0 } else { libc::FD_CLOEXEC }) };
}

fn mapped<R>(fd: RawFd, size: usize, f: impl FnOnce(&mut [u8]) -> R) -> io::Result<R> {
    // SAFETY: `size` bytes are there, and nobody else has them.
    unsafe {
        let p = libc::mmap(std::ptr::null_mut(), size, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_SHARED, fd, 0);
        if p == libc::MAP_FAILED {
            return Err(io::Error::last_os_error());
        }
        let r = f(std::slice::from_raw_parts_mut(p.cast(), size));
        libc::munmap(p, size);
        Ok(r)
    }
}

/// Returns only when it did not work: all is as before then.
pub fn become_version(path: &str, all: &Service) -> io::Error {
    let _gate = GATE.write().unwrap();
    let (mut list, mut rest, mut open) = (vec![], vec![], vec![crate::start::LISTENER]);
    for t in all.all() {
        let mut now = t.now.lock().unwrap();
        let picture = now.whole();
        list.push(Saved {
            id: t.id.clone(),
            host: t.host.clone(),
            master: t.pty.master.as_raw_fd(),
            pid: t.pty.pid,
            child: t.pty.child,
            started: t.started,
            size: now.size,
            end: now.end,
            away: now.away.clone(),
            ended: now.ended,
            closed: now.closed,
            look: now.core.looks().clone(),
            board: now.core.news().board.clone(),
            answered: now.answered,
            marks: now.marks.clone(),
            given_name: now.given_name.clone(),
            loose: now.loose,
            kept: now.kept.len(),
            picture: picture.len(),
        });
        open.push(t.pty.master.as_raw_fd());
        rest.extend_from_slice(now.kept.make_contiguous());
        rest.extend(picture);
    }
    let head = serde_json::to_vec(&list).expect("plain values");
    let size = 8 + head.len() + rest.len();
    let mut go = || -> io::Result<io::Error> {
        let path = CString::new(path)?;
        let m = memory(size)?;
        mapped(m.as_raw_fd(), size, |b| {
            b[..8].copy_from_slice(&(head.len() as u64).to_be_bytes());
            b[8..8 + head.len()].copy_from_slice(&head);
            b[8 + head.len()..].copy_from_slice(&rest);
        })?;
        open.push(m.as_raw_fd());
        let args = ["carterm-service".into(), "--resume".into(), m.as_raw_fd().to_string(), size.to_string()].map(|a: String| CString::new(a).unwrap());
        let argv: Vec<_> = args.iter().map(|a| a.as_ptr()).chain([std::ptr::null()]).collect();
        let env: Vec<_> = crate::shell::own_env().filter_map(|(k, v)| CString::new(format!("{k}={v}")).ok()).collect();
        let env: Vec<_> = env.iter().map(|e| e.as_ptr()).chain([std::ptr::null()]).collect();
        open.iter().for_each(|f| keep_open(*f, true));
        crate::pty::usual_files();
        // SAFETY: the lists end with null. Other threads end with this version.
        unsafe { libc::execve(path.as_ptr(), argv.as_ptr(), env.as_ptr()) };
        let e = io::Error::last_os_error();
        crate::pty::have_more_files();
        open.iter().for_each(|f| keep_open(*f, false));
        Ok(e)
    };
    go().unwrap_or_else(|e| e)
}

pub fn restore(fd: RawFd, size: usize, all: &Arc<Service>) {
    // SAFETY: this process's version before made it for us.
    let m = unsafe { OwnedFd::from_raw_fd(fd) };
    let b = mapped(m.as_raw_fd(), size, |b| b.to_vec()).expect("what the version before left");
    let (head, mut rest) = b[8..].split_at(u64::from_be_bytes(b[..8].try_into().unwrap()) as usize);
    let list: Vec<Saved> = serde_json::from_slice(head).expect("what the version before left");
    // Other children: Tailscale's line, which ends with the version that started it.
    for p in crate::os::children(std::process::id() as i32).into_iter().filter(|p| list.iter().all(|s| s.pid != *p)) {
        // SAFETY: nobody else waits for it.
        std::thread::spawn(move || unsafe { libc::waitpid(p, std::ptr::null_mut(), 0) });
    }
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
        now.marks = s.marks;
        now.given_name = s.given_name;
        now.loose = s.loose;
        keep_open(s.master, false);
        // SAFETY: open since before.
        let pty = Pty { master: unsafe { OwnedFd::from_raw_fd(s.master) }, pid: s.pid, child: s.child };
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

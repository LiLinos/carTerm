//! A program on a pseudo-terminal of its own.
use crate::wire::Size;
use std::collections::BTreeMap;
use std::ffi::{CString, c_char, c_int, c_ushort};
use std::io;
use std::os::fd::{AsFd, AsRawFd, BorrowedFd, FromRawFd, OwnedFd};
use std::sync::{Mutex, OnceLock};

unsafe extern "C" {
    fn carterm_pty_spawn(
        path: *const c_char, argv: *const *const c_char, envp: *const *const c_char, cwd: *const c_char,
        cols: c_ushort, rows: c_ushort, px_w: c_ushort, px_h: c_ushort, master: *mut c_int, pid: *mut libc::pid_t,
    ) -> c_int;
    fn carterm_pty_resize(master: c_int, cols: c_ushort, rows: c_ushort, px_w: c_ushort, px_h: c_ushort) -> c_int;
}

/// How its terminal takes what is typed: as lines, as lines that nobody is to see, or as it
/// comes, for a program that shows it itself.
#[derive(Clone, Copy, PartialEq)]
pub enum Mode {
    Shown,
    Hidden,
    Raw,
}

pub struct Pty {
    pub master: OwnedFd,
    pub pid: libc::pid_t,
    /// Started by this process; otherwise by carTerm, and how it ended is not ours to know.
    pub child: bool,
}

/// How many files a program may have open is as it was when this process began, which itself
/// needs a few for every terminal.
static USUAL: OnceLock<libc::rlimit> = OnceLock::new();
fn limit(l: &libc::rlimit) {
    // SAFETY: plain call.
    unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, l) };
}
/// For what runs in place of this process, or is started by it.
pub fn usual_files() {
    if let Some(l) = USUAL.get() {
        limit(l);
    }
}
const MORE: libc::rlim_t = 8192;
pub fn have_more_files() {
    let l = USUAL.get_or_init(|| {
        let mut l = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
        // SAFETY: plain call.
        unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut l) };
        l
    });
    limit(&libc::rlimit { rlim_cur: l.rlim_max.min(MORE), rlim_max: l.rlim_max });
}

/// Between a terminal's being made and its being marked as not to be inherited, no other
/// program may start.
static STARTING: Mutex<()> = Mutex::new(());
/// The same goes for other descriptors.
pub fn alone<T>(f: impl FnOnce() -> T) -> T {
    let _one = STARTING.lock().unwrap();
    f()
}

fn pixels(n: u32) -> c_ushort {
    n.min(u16::MAX as u32) as c_ushort
}

impl Pty {
    /// The environment is `env` alone.
    pub fn start(argv: Vec<String>, cwd: String, env: BTreeMap<String, String>, size: Size) -> io::Result<Pty> {
        let c = |s: String| CString::new(s).map_err(|_| io::Error::other("a zero byte in it"));
        let argv = argv.into_iter().map(c).collect::<io::Result<Vec<_>>>()?;
        if argv.is_empty() {
            return Err(io::Error::other("no program"));
        }
        let cwd = c(cwd)?;
        let env = env.into_iter().map(|(k, v)| c(format!("{k}={v}"))).collect::<io::Result<Vec<_>>>()?;
        let list = |v: &[CString]| v.iter().map(|s| s.as_ptr()).chain([std::ptr::null()]).collect::<Vec<_>>();
        let (args, envp) = (list(&argv), list(&env));
        let (mut master, mut pid) = (-1, -1);
        let _one = STARTING.lock().unwrap();
        usual_files();
        // SAFETY: the lists end with null, and what they point to lives until the call returns.
        unsafe {
            let r = carterm_pty_spawn(args[0], args.as_ptr(), envp.as_ptr(), cwd.as_ptr(), size.cols.max(1), size.rows.max(1), pixels(size.width), pixels(size.height), &mut master, &mut pid);
            let e = io::Error::last_os_error();
            have_more_files();
            if r != 0 {
                return Err(e);
            }
            libc::fcntl(master, libc::F_SETFD, libc::FD_CLOEXEC);
            Ok(Pty { master: OwnedFd::from_raw_fd(master), pid, child: true })
        }
    }

    pub fn taken(master: OwnedFd) -> Pty {
        // SAFETY: plain call.
        let pid = unsafe { libc::tcgetsid(master.as_raw_fd()) };
        Pty { master, pid, child: false }
    }

    pub fn resize(&self, size: Size) {
        // SAFETY: the descriptor is open as long as self is.
        unsafe { carterm_pty_resize(self.master.as_raw_fd(), size.cols.max(1), size.rows.max(1), pixels(size.width), pixels(size.height)) };
    }

    /// For whoever is to have it as well.
    pub fn fd(&self) -> Option<BorrowedFd<'_>> {
        Some(self.master.as_fd())
    }
    /// It has printed something, or nothing will follow: within so many milliseconds (-1: however long).
    pub fn prints(&self, ms: i32) -> bool {
        self.ready(libc::POLLIN, ms)
    }
    fn ready(&self, events: i16, ms: i32) -> bool {
        let mut p = libc::pollfd { fd: self.master.as_raw_fd(), events, revents: 0 };
        // SAFETY: one entry.
        unsafe {
            loop {
                match libc::poll(&mut p, 1, ms) {
                    n if n >= 0 => return n > 0,
                    _ if io::Error::last_os_error().kind() != io::ErrorKind::Interrupted => return true,
                    _ => {}
                }
            }
        }
    }

    /// 0 at the end of the output, when all who had the terminal open have closed it.
    pub fn read(&self, b: &mut [u8]) -> usize {
        loop {
            // SAFETY: room for as much as is said.
            let n = unsafe { libc::read(self.master.as_raw_fd(), b.as_mut_ptr().cast(), b.len()) };
            if n >= 0 {
                return n as usize;
            }
            if io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
                return 0;
            }
        }
    }

    /// An answer of the terminal. One that the program does not make room for is lost: whoever
    /// reads its output must not wait for it.
    pub fn answer(&self, b: &[u8]) {
        if !b.is_empty() && self.ready(libc::POLLOUT, 0) {
            // SAFETY: as much as is there.
            unsafe { libc::write(self.master.as_raw_fd(), b.as_ptr().cast(), b.len()) };
        }
    }

    /// What somebody types: all of it, if the program makes room within two seconds.
    pub fn typed(&self, mut b: &[u8]) -> bool {
        while !b.is_empty() {
            if !self.ready(libc::POLLOUT, 2000) {
                return false;
            }
            // SAFETY: as much as is there. No more than the terminal surely takes: it is not to wait.
            match unsafe { libc::write(self.master.as_raw_fd(), b.as_ptr().cast(), b.len().min(512)) } {
                n if n > 0 => b = &b[n as usize..],
                _ if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted => {}
                _ => return false,
            }
        }
        true
    }

    pub fn line(&self) -> Mode {
        // SAFETY: filled in when it succeeds.
        let t = unsafe {
            let mut t: libc::termios = std::mem::zeroed();
            if libc::tcgetattr(self.master.as_raw_fd(), &mut t) != 0 {
                return Mode::Shown;
            }
            t
        };
        match (t.c_lflag & libc::ICANON != 0, t.c_lflag & libc::ECHO != 0) {
            (true, true) => Mode::Shown,
            (true, false) => Mode::Hidden,
            _ => Mode::Raw,
        }
    }
    /// The process in front.
    pub fn front(&self) -> Option<i32> {
        // SAFETY: plain call.
        Some(unsafe { libc::tcgetpgrp(self.master.as_raw_fd()) }).filter(|p| *p > 0)
    }

    pub fn hang_up(&self) {
        self.signal(libc::SIGHUP);
    }
    pub fn kill(&self) {
        self.signal(libc::SIGKILL);
    }
    /// Only while the program has not been waited for: its number is still its own. Of one that
    /// is not our child, the terminal tells.
    fn signal(&self, n: c_int) {
        // SAFETY: plain calls.
        unsafe {
            if self.pid > 1 && (self.child || libc::tcgetsid(self.master.as_raw_fd()) == self.pid) {
                libc::kill(-self.pid, n);
                libc::kill(self.pid, n);
            }
        }
    }

    /// Waits until it has ended, but leaves its number taken.
    pub fn ended(&self) {
        // SAFETY: a zeroed siginfo_t is what waitid fills in.
        unsafe {
            let mut info: libc::siginfo_t = std::mem::zeroed();
            while self.child && libc::waitid(libc::P_PID, self.pid as libc::id_t, &mut info, libc::WEXITED | libc::WNOWAIT) != 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {}
        }
    }

    pub fn reap(&self) -> i32 {
        let mut s = 0;
        // SAFETY: plain call.
        unsafe { while self.child && libc::waitpid(self.pid, &mut s, 0) < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {} }
        if libc::WIFSIGNALED(s) { 128 + libc::WTERMSIG(s) } else { libc::WEXITSTATUS(s) }
    }
}

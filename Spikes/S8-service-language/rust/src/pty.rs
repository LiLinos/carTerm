//! A program on a pseudo-terminal of its own.
use crate::wire::Size;
use std::ffi::{CString, OsString, c_char, c_int, c_ushort};
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::ffi::OsStringExt;
use std::sync::Mutex;

unsafe extern "C" {
    fn carterm_pty_spawn(
        path: *const c_char, argv: *const *const c_char, envp: *const *const c_char, cwd: *const c_char,
        cols: c_ushort, rows: c_ushort, px_w: c_ushort, px_h: c_ushort, master: *mut c_int, pid: *mut libc::pid_t,
    ) -> c_int;
    fn carterm_pty_resize(master: c_int, cols: c_ushort, rows: c_ushort, px_w: c_ushort, px_h: c_ushort) -> c_int;
}

pub struct Pty {
    pub master: OwnedFd,
    pub pid: libc::pid_t,
}

/// Between a terminal's being made and its being marked as not to be inherited, no other
/// program may start.
static STARTING: Mutex<()> = Mutex::new(());

impl Pty {
    pub fn start(argv: Vec<String>, cwd: Option<String>, more: impl IntoIterator<Item = (String, String)>, size: Size) -> io::Result<Pty> {
        let c = |s: Vec<u8>| CString::new(s).map_err(|_| io::Error::other("a zero byte in it"));
        let argv = argv.into_iter().map(|a| c(a.into_bytes())).collect::<io::Result<Vec<_>>>()?;
        if argv.is_empty() {
            return Err(io::Error::other("no program"));
        }
        let cwd = cwd.map(|d| c(d.into_bytes())).transpose()?;
        let mut env: std::collections::BTreeMap<OsString, OsString> = std::env::vars_os().collect();
        env.insert("TERM".into(), "xterm-256color".into());
        env.extend(more.into_iter().map(|(k, v)| (k.into(), v.into())));
        let env = env.into_iter().map(|(k, v)| c([k.into_vec(), v.into_vec()].join(&b'='))).collect::<io::Result<Vec<_>>>()?;
        let list = |v: &[CString]| v.iter().map(|s| s.as_ptr()).chain([std::ptr::null()]).collect::<Vec<_>>();
        let (args, envp) = (list(&argv), list(&env));
        let (mut master, mut pid) = (-1, -1);
        let _one = STARTING.lock().unwrap();
        // SAFETY: the lists end with null, and what they point to lives until the call returns.
        unsafe {
            let dir = cwd.as_ref().map_or(std::ptr::null(), |d| d.as_ptr());
            if carterm_pty_spawn(args[0], args.as_ptr(), envp.as_ptr(), dir, size.cols.0, size.rows.0, 0, 0, &mut master, &mut pid) != 0 {
                return Err(io::Error::last_os_error());
            }
            libc::fcntl(master, libc::F_SETFD, libc::FD_CLOEXEC);
            Ok(Pty { master: OwnedFd::from_raw_fd(master), pid })
        }
    }

    pub fn resize(&self, size: Size) {
        // SAFETY: the descriptor is open as long as self is.
        unsafe { carterm_pty_resize(self.master.as_raw_fd(), size.cols.0, size.rows.0, 0, 0) };
    }

    pub fn hang_up(&self) {
        // SAFETY: only while the program has not been waited for: its number is still its own.
        // One that has only just started has no group yet.
        unsafe {
            if libc::kill(-self.pid, libc::SIGHUP) != 0 {
                libc::kill(self.pid, libc::SIGHUP);
            }
        }
    }

    /// Waits until it has ended, but leaves its number taken.
    pub fn ended(&self) {
        // SAFETY: a zeroed siginfo_t is what waitid fills in.
        unsafe {
            let mut info: libc::siginfo_t = std::mem::zeroed();
            while libc::waitid(libc::P_PID, self.pid as libc::id_t, &mut info, libc::WEXITED | libc::WNOWAIT) != 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {}
        }
    }

    pub fn reap(&self) -> i32 {
        let mut s = 0;
        // SAFETY: plain call.
        unsafe { while libc::waitpid(self.pid, &mut s, 0) < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {} }
        if libc::WIFSIGNALED(s) { 128 + libc::WTERMSIG(s) } else { libc::WEXITSTATUS(s) }
    }
}

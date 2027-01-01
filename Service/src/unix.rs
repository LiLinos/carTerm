//! What Linux and macOS have in common, and Windows does otherwise (`windows/os.rs`).
use crate::os::Network;
use std::ffi::{CStr, CString};
use std::fs::{File, Metadata};
use std::io::{self, Read};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::os::fd::{AsFd, AsRawFd, RawFd};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{ChildStdout, Command};
use std::time::Duration;

pub use std::os::fd::{BorrowedFd, OwnedFd};
use std::os::unix::fs::PermissionsExt;
pub use std::os::unix::fs::{DirBuilderExt, FileExt, MetadataExt, OpenOptionsExt};
pub use std::os::unix::net::{UnixListener, UnixStream};

/// Where a path of the page's leads here, and how one of here is called there.
pub fn own(path: &str) -> PathBuf {
    path.into()
}
pub fn said(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}
pub fn may_write(path: &str) -> bool {
    CString::new(path).is_ok_and(|p| {
        // SAFETY: ends with a zero.
        unsafe { libc::access(p.as_ptr(), libc::W_OK) == 0 }
    })
}
/// Of what belongs to a file and is not in it: whose it is, and who may do what.
pub fn rights(m: &Metadata) -> (u32, u32, u32) {
    (m.uid(), m.gid(), m.mode())
}
/// In place of what is there. That may be running.
pub fn put(from: &Path, to: &Path) -> io::Result<()> {
    let beside = to.with_file_name("new");
    std::fs::copy(from, &beside)?;
    let runs = std::fs::metadata(from)?.mode() & 0o100 != 0;
    std::fs::set_permissions(&beside, std::fs::Permissions::from_mode(if runs { 0o700 } else { 0o600 }))?;
    std::fs::rename(&beside, to)
}
pub fn names(_: &Path, m: &Metadata) -> u64 {
    m.nlink()
}
/// `new` takes the place of `old`, with all that belongs to that one; false: it cannot have that.
pub fn inherit(old: &str, new: &Path) -> bool {
    let c = |p: &str| CString::new(p).unwrap_or_default();
    super::os::copy_attributes(&c(old), &c(&new.to_string_lossy()))
}
pub fn rename(new: &Path, old: &str) -> io::Result<()> {
    std::fs::rename(new, old)
}
pub fn permit(p: &Path, mode: u32) -> io::Result<()> {
    std::fs::set_permissions(p, std::fs::Permissions::from_mode(mode & 0o7777))
}
/// Open as far as it takes to say when it was changed.
pub fn touched(p: &Path) -> io::Result<File> {
    File::open(p).or_else(|_| File::options().write(true).open(p))
}
pub fn leads(to: &str, at: &Path) -> io::Result<()> {
    std::os::unix::fs::symlink(to, at)
}

pub fn home() -> String {
    if let Some(h) = std::env::var("HOME").ok().filter(|h| h.starts_with('/')) {
        return h;
    }
    // SAFETY: the entry is copied before anybody asks again; only its text is used.
    unsafe {
        let p = libc::getpwuid(libc::getuid());
        if p.is_null() { "/".into() } else { CStr::from_ptr((*p).pw_dir).to_string_lossy().into_owned() }
    }
}
/// Where all of ours is.
pub fn ours() -> PathBuf {
    PathBuf::from(home()).join(".carterm")
}
/// Where a shell is by its own word: the system knows better.
pub fn place(_: &[u8]) -> Option<String> {
    None
}
/// Names with a dot are all there are.
pub fn is_hidden(_: &std::fs::DirEntry) -> bool {
    false
}
/// Those that a pattern of a shell fits.
pub fn fitting(pattern: &str) -> Vec<PathBuf> {
    let Ok(p) = CString::new(pattern) else { return vec![] };
    // SAFETY: filled in by the call and freed after its last use.
    unsafe {
        let mut g: libc::glob_t = std::mem::zeroed();
        let ok = libc::glob(p.as_ptr(), 0, None, &mut g) == 0;
        let all = if ok { (0..g.gl_pathc as usize).map(|i| CStr::from_ptr(*g.gl_pathv.add(i)).to_string_lossy().into_owned().into()).collect() } else { vec![] };
        libc::globfree(&mut g);
        all
    }
}

/// The output, as it is: `io::stdout` looks for lines.
pub fn out() -> io::Result<File> {
    Ok(io::stdout().as_fd().try_clone_to_owned()?.into())
}
/// A command line from another machine, and what it is to find in its environment: for the
/// user's shell, as sshd has it done.
pub fn line(command: &str, shell: Option<&str>) -> (Vec<String>, Option<(String, String)>) {
    ([shell.filter(|s| !s.is_empty()).unwrap_or("/bin/sh"), "-c", command].map(String::from).into(), None)
}
/// One of ssh's programs.
pub fn ssh(name: &str, words: &[&str]) -> Command {
    let mut c = Command::new(name);
    c.args(words);
    c
}
/// Ours by another of its names, which decides what it does (`setup::is_called`).
pub fn called(program: &Path, name: &str) -> Command {
    let mut c = Command::new(program);
    c.arg0(name);
    c
}
/// One of the system's own, for somebody who may be looking.
pub fn helper(name: &str) -> Command {
    Command::new(name)
}
/// Says so to `f` when somebody wants us to stop, instead of that being the end at once.
pub fn heeds(f: impl Fn() + Send + 'static) {
    static TOLD: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(-1);
    extern "C" fn note(n: std::ffi::c_int) {
        // SAFETY: one byte, and nothing that a signal handler may not do.
        unsafe { libc::write(TOLD.load(std::sync::atomic::Ordering::SeqCst), [n as u8].as_ptr().cast(), 1) };
    }
    // SAFETY: the lists are filled in here. Those that we start have the usual answers again.
    let told = unsafe {
        let mut ends = [-1; 2];
        libc::pipe(ends.as_mut_ptr());
        ends.iter().for_each(|e| _ = libc::fcntl(*e, libc::F_SETFD, libc::FD_CLOEXEC));
        TOLD.store(ends[1], std::sync::atomic::Ordering::SeqCst);
        let mut a: libc::sigaction = std::mem::zeroed();
        a.sa_sigaction = note as extern "C" fn(std::ffi::c_int) as usize;
        a.sa_flags = libc::SA_RESTART;
        for n in [libc::SIGTERM, libc::SIGINT, libc::SIGHUP] {
            libc::sigaction(n, &a, std::ptr::null_mut());
        }
        ends[0]
    };
    std::thread::spawn(move || {
        let (mut n, mut times) = (0u8, 0);
        // SAFETY: room for one byte.
        while unsafe { libc::read(told, (&raw mut n).cast(), 1) } == 1 {
            f();
            times += 1;
            // Whoever presses it again does not want to wait.
            if times > 1 {
                std::process::exit(130);
            }
        }
    });
}
/// How wide the terminal is that our output goes to.
pub fn columns() -> Option<usize> {
    // SAFETY: room for one, filled in when it answers 0.
    let mut w: libc::winsize = unsafe { std::mem::zeroed() };
    (unsafe { libc::ioctl(1, libc::TIOCGWINSZ, &mut w) } == 0 && w.ws_col > 0).then_some(w.ws_col as usize)
}
/// How many seconds the clock here is ahead of UTC at that time.
pub fn from_utc(t: i64) -> i64 {
    // SAFETY: filled in by the call.
    unsafe {
        let mut m: libc::tm = std::mem::zeroed();
        libc::localtime_r(&(t as _), &mut m);
        m.tm_gmtoff as i64
    }
}
/// Somebody may be at it.
pub fn has_terminal() -> bool {
    File::open("/dev/tty").is_ok()
}
/// The variables say it.
pub fn is_chinese() -> bool {
    false
}
/// How one of our scripts for `/bin/sh` is run here, with what it is given.
pub fn script(argv: Vec<String>) -> Vec<String> {
    argv
}
/// What listens; None: a script tells (`kit.json`).
pub fn listeners() -> Option<String> {
    None
}
/// One that is run for what it says: nobody sees it.
pub fn quietly(c: &mut Command) -> &mut Command {
    c
}

/// What a program that goes on says, and what else may happen meanwhile.
pub struct Output(ChildStdout);
impl Output {
    pub fn new(out: ChildStdout) -> io::Result<Output> {
        Ok(Output(out))
    }
    /// Whether there is something of it, and whether the network has changed: within so many
    /// milliseconds (-1: however long).
    pub fn wait(&mut self, net: Option<&Network>, ms: i32) -> (bool, bool) {
        let entry = |fd| libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
        let mut p = [entry(self.0.as_raw_fd()), entry(net.map_or(-1, |n| n.fd))];
        // SAFETY: two entries.
        unsafe { libc::poll(p.as_mut_ptr(), 2, ms) };
        (p[0].revents != 0, p[1].revents != 0)
    }
    /// 0: the end.
    pub fn read(&mut self, b: &mut [u8]) -> usize {
        self.0.read(b).unwrap_or(0)
    }
}

/// Something to read, or the end: within so many milliseconds (-1: however long).
pub fn readable(fd: RawFd, ms: i32) -> bool {
    let mut p = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
    // SAFETY: one entry.
    unsafe { libc::poll(&mut p, 1, ms) > 0 }
}

/// To a program on this machine, if one listens there.
pub fn near(a: &SocketAddr) -> io::Result<TcpStream> {
    TcpStream::connect_timeout(a, Duration::from_secs(5))
}
/// Until somebody connects.
pub fn comes(l: &TcpListener) {
    readable(l.as_raw_fd(), -1);
}

/// One end of a talk between a browser and a program (`doors.rs`): a socket of whichever kind.
pub struct End(File);
impl End {
    /// No more comes from here.
    pub fn said(&self) {
        // SAFETY: plain call; it is open.
        unsafe { libc::shutdown(self.0.as_raw_fd(), libc::SHUT_WR) };
    }
    pub fn over(&self) {
        // SAFETY: as above.
        unsafe { libc::shutdown(self.0.as_raw_fd(), libc::SHUT_RDWR) };
    }
}
impl From<TcpStream> for End {
    fn from(s: TcpStream) -> End {
        End(OwnedFd::from(s).into())
    }
}
impl From<UnixStream> for End {
    fn from(s: UnixStream) -> End {
        End(OwnedFd::from(s).into())
    }
}
impl io::Read for &End {
    fn read(&mut self, b: &mut [u8]) -> io::Result<usize> {
        (&self.0).read(b)
    }
}
impl io::Write for &End {
    fn write(&mut self, b: &[u8]) -> io::Result<usize> {
        (&self.0).write(b)
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

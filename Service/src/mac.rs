//! What only macOS does so; `linux.rs` has the same for Linux.
pub use crate::unix::*;
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::io;
use std::mem::{size_of, zeroed};
use std::net::Ipv4Addr;
use std::ops::Range;
use std::os::fd::{AsRawFd, FromRawFd};
use std::process::Command;
use std::ptr::null_mut;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

unsafe extern "C" {
    fn CC_SHA1(p: *const c_void, n: u32, out: *mut u8) -> *mut u8;
    fn CC_SHA256(p: *const c_void, n: u32, out: *mut u8) -> *mut u8;
    fn carterm_log(s: *const c_char, bad: c_int);
    fn carterm_plugged_in() -> c_int;
    fn carterm_stay_awake(on: c_int);
    fn carterm_secure(host: *const c_char, port: *const c_char, at: *const c_char, seconds: c_int) -> c_int;
    fn notify_register_file_descriptor(name: *const c_char, fd: *mut c_int, flags: c_int, token: *mut c_int) -> u32;
    fn notify_cancel(token: c_int) -> u32;
    fn proc_listchildpids(pid: libc::pid_t, buf: *mut c_void, size: c_int) -> c_int;
    fn devname(dev: libc::dev_t, kind: libc::mode_t) -> *const c_char;
}

pub fn log(s: &str, bad: bool) {
    let s = CString::new(s.replace('\0', "")).unwrap();
    // SAFETY: plain call.
    unsafe { carterm_log(s.as_ptr(), bad as c_int) };
}

/// To that name's program, over the system's TLS, within so many seconds.
pub fn secure(host: &str, port: &str, within: i32) -> io::Result<OwnedFd> {
    let to = |at: &str| {
        let [h, p, at] = [host, port, at].map(|s| CString::new(s).unwrap_or_default());
        // SAFETY: these are strings for as long as it takes; the descriptor is ours from here on.
        unsafe {
            let fd = carterm_secure(h.as_ptr(), p.as_ptr(), at.as_ptr(), within);
            (fd >= 0).then(|| OwnedFd::from_raw_fd(fd))
        }
    };
    let began = Instant::now();
    // Only Tailscale knows its names, and other programs change whom the system asks.
    let by_tailscale = || {
        let o = Command::new("/usr/bin/dig").args(["+short", "+time=2", "+tries=1", "@100.100.100.100", host]).output().ok()?;
        to(&String::from_utf8_lossy(&o.stdout).lines().find_map(|l| l.parse::<Ipv4Addr>().ok())?.to_string())
    };
    let its = to(host).or_else(|| if host.ends_with(".ts.net") && began.elapsed() < Duration::from_secs(3) { by_tailscale() } else { None });
    its.ok_or_else(|| io::Error::new(io::ErrorKind::NotConnected, format!("{host} does not answer")))
}

pub fn sha1(b: &[u8]) -> [u8; 20] {
    let mut o = [0; 20];
    // SAFETY: room for as much as it writes.
    unsafe { CC_SHA1(b.as_ptr().cast(), b.len() as u32, o.as_mut_ptr()) };
    o
}
pub fn sha256(b: &[u8]) -> [u8; 32] {
    let mut o = [0; 32];
    // SAFETY: as above.
    unsafe { CC_SHA256(b.as_ptr().cast(), b.len() as u32, o.as_mut_ptr()) };
    o
}
pub fn random(b: &mut [u8]) {
    // SAFETY: as above.
    unsafe { libc::arc4random_buf(b.as_mut_ptr().cast(), b.len()) };
}

/// Whether whoever is at the other end is this user.
pub fn is_ours(s: &UnixStream) -> bool {
    let (mut user, mut group) = (0, 0);
    // SAFETY: plain calls.
    unsafe { libc::getpeereid(s.as_raw_fd(), &mut user, &mut group) == 0 && user == libc::getuid() }
}

/// Memory without a name, `size` bytes.
pub fn memory(size: usize) -> io::Result<OwnedFd> {
    let name = CString::new(format!("/carterm.s{:x}", std::process::id())).unwrap();
    // SAFETY: plain calls; the descriptor is ours.
    unsafe {
        let fd = libc::shm_open(name.as_ptr(), libc::O_RDWR | libc::O_CREAT | libc::O_EXCL, 0o600);
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        libc::shm_unlink(name.as_ptr());
        let fd = OwnedFd::from_raw_fd(fd);
        if libc::ftruncate(fd.as_raw_fd(), size as libc::off_t) != 0 { Err(io::Error::last_os_error()) } else { Ok(fd) }
    }
}

/// The app has a name for it.
pub fn hostname() -> String {
    String::new()
}
pub fn is_plugged_in() -> bool {
    // SAFETY: plain call.
    unsafe { carterm_plugged_in() != 0 }
}
/// Whether this Mac may go to sleep by itself. By one thread only.
pub fn stay_awake(on: bool) {
    // SAFETY: plain call.
    unsafe { carterm_stay_awake(on as c_int) };
}

/// `fd` can be read after every change of the network: another Wi-Fi, a cable, a VPN.
pub struct Network {
    pub fd: c_int,
    token: c_int,
}
impl Network {
    pub fn watch() -> Option<Network> {
        Network::of(c"com.apple.system.config.network_change")
    }
    fn of(name: &std::ffi::CStr) -> Option<Network> {
        let mut n = Network { fd: -1, token: 0 };
        // SAFETY: room for both numbers. No program starts meanwhile and gets the descriptor.
        let bad = crate::pty::alone(|| unsafe {
            let bad = notify_register_file_descriptor(name.as_ptr(), &mut n.fd, 0, &mut n.token);
            if bad == 0 {
                libc::fcntl(n.fd, libc::F_SETFD, libc::FD_CLOEXEC);
            }
            bad
        });
        if bad != 0 {
            std::mem::forget(n);
            return None;
        }
        Some(n)
    }
    /// Once it can be read.
    pub fn seen(&mut self) {
        let mut b = [0u8; 64];
        // SAFETY: room for as much.
        unsafe { libc::read(self.fd, b.as_mut_ptr().cast(), b.len()) };
    }
}
impl Drop for Network {
    fn drop(&mut self) {
        // SAFETY: ours; closes the descriptor.
        unsafe { notify_cancel(self.token) };
    }
}


/// The first bytes of `b`, as text.
fn text(b: &[u8]) -> String {
    String::from_utf8_lossy(&b[..b.iter().position(|c| *c == 0).unwrap_or(b.len())]).into_owned()
}
pub fn name(pid: i32) -> Option<String> {
    let mut b = [0u8; 256];
    // SAFETY: room for as much as is said.
    let n = unsafe { libc::proc_name(pid, b.as_mut_ptr().cast(), b.len() as u32) };
    (n > 0).then(|| text(&b))
}
pub fn path(pid: i32) -> Option<String> {
    let mut p = [0u8; 4096];
    // SAFETY: room for as much as is said.
    (unsafe { libc::proc_pidpath(pid, p.as_mut_ptr().cast(), p.len() as u32) } > 0).then(|| text(&p))
}
pub fn children(pid: i32) -> Vec<i32> {
    let mut c = [0i32; 256];
    // SAFETY: room for as much as is said.
    let n = unsafe { proc_listchildpids(pid, c.as_mut_ptr().cast(), size_of::<[i32; 256]>() as c_int) };
    c.into_iter().take(n.clamp(0, 256) as usize).filter(|p| *p > 0).collect()
}
/// Who has started it. Also of those of other users, as `login` is.
pub fn parent(pid: i32) -> Option<i32> {
    // `struct proc_bsdshortinfo`: its own number, that of its parent, and more.
    let mut i = [0u32; 16];
    // SAFETY: as large as is said.
    let n = unsafe { libc::proc_pidinfo(pid, 13, 0, i.as_mut_ptr().cast(), 64) };
    (n == 64).then_some(i[1] as i32).filter(|p| *p > 0)
}
pub fn directory(pid: i32) -> Option<String> {
    // SAFETY: a zeroed structure that is filled in, as large as is said.
    unsafe {
        let mut i: libc::proc_vnodepathinfo = zeroed();
        let size = size_of::<libc::proc_vnodepathinfo>() as c_int;
        if libc::proc_pidinfo(pid, libc::PROC_PIDVNODEPATHINFO, 0, (&raw mut i).cast(), size) != size {
            return None;
        }
        let p = std::slice::from_raw_parts((&raw const i.pvi_cdir.vip_path).cast::<u8>(), libc::MAXPATHLEN as usize);
        Some(text(p)).filter(|p| !p.is_empty())
    }
}

/// Its command line, and after so many words its environment; empty when it cannot be read.
fn words(pid: i32) -> (usize, Vec<String>) {
    let mut mib = [libc::CTL_KERN, libc::KERN_PROCARGS2, pid];
    let mut size = 0;
    // SAFETY: first how large it is, then with that much room.
    let b = unsafe {
        if libc::sysctl(mib.as_mut_ptr(), 3, std::ptr::null_mut(), &mut size, std::ptr::null_mut(), 0) != 0 {
            return (0, vec![]);
        }
        let mut b = vec![0u8; size];
        if libc::sysctl(mib.as_mut_ptr(), 3, b.as_mut_ptr().cast(), &mut size, std::ptr::null_mut(), 0) != 0 || size < 5 {
            return (0, vec![]);
        }
        b.truncate(size);
        b
    };
    let count = i32::from_ne_bytes([b[0], b[1], b[2], b[3]]).max(0) as usize;
    // The program's path, padding, and then the words.
    let rest = &b[4..];
    let rest = &rest[rest.iter().position(|c| *c == 0).unwrap_or(rest.len())..];
    let rest = &rest[rest.iter().position(|c| *c != 0).unwrap_or(rest.len())..];
    (count, rest.split(|c| *c == 0).map(|w| String::from_utf8_lossy(w).into_owned()).collect())
}
pub fn arguments(pid: i32) -> Vec<String> {
    let (n, mut w) = words(pid);
    w.truncate(n);
    w
}
pub fn environment(pid: i32, name: &str) -> Option<String> {
    let (n, w) = words(pid);
    w.into_iter().skip(n).find_map(|w| w.strip_prefix(name)?.strip_prefix('=').map(String::from))
}

/// Owner, permissions, access lists and extended attributes of a file for another one.
pub fn copy_attributes(from: &CStr, to: &CStr) -> bool {
    // SAFETY: both end with a zero. The time comes along: it is now.
    unsafe {
        libc::copyfile(from.as_ptr(), to.as_ptr(), std::ptr::null_mut(), libc::COPYFILE_SECURITY | libc::COPYFILE_XATTR) == 0
            && libc::utimes(to.as_ptr(), std::ptr::null()) == 0
    }
}

fn about(pid: i32) -> Option<libc::proc_bsdinfo> {
    // SAFETY: a zeroed structure that is filled in, as large as is said.
    unsafe {
        let mut i: libc::proc_bsdinfo = zeroed();
        let size = size_of::<libc::proc_bsdinfo>() as c_int;
        (libc::proc_pidinfo(pid, libc::PROC_PIDTBSDINFO, 0, (&raw mut i).cast(), size) == size).then_some(i)
    }
}
/// The terminal it belongs to.
pub fn tty(pid: i32) -> Option<String> {
    // SAFETY: plain call; the name is the library's.
    unsafe {
        let n = devname(about(pid)?.e_tdev as libc::dev_t, libc::S_IFCHR);
        (!n.is_null()).then(|| format!("/dev/{}", CStr::from_ptr(n).to_string_lossy()))
    }
}
/// When it began.
pub fn since(pid: i32) -> Option<SystemTime> {
    about(pid).map(|i| UNIX_EPOCH + Duration::new(i.pbi_start_tvsec, i.pbi_start_tvusec as u32 * 1000))
}

#[link(name = "icucore")]
unsafe extern "C" {
    fn uregex_open(p: *const u16, n: i32, flags: u32, at: *mut c_void, status: *mut c_int) -> *mut c_void;
    fn uregex_clone(r: *mut c_void, status: *mut c_int) -> *mut c_void;
    fn uregex_close(r: *mut c_void);
    fn uregex_setText(r: *mut c_void, p: *const u16, n: i32, status: *mut c_int);
    fn uregex_findNext(r: *mut c_void, status: *mut c_int) -> i8;
    fn uregex_groupCount(r: *mut c_void, status: *mut c_int) -> i32;
    fn uregex_start(r: *mut c_void, group: i32, status: *mut c_int) -> i32;
    fn uregex_end(r: *mut c_void, group: i32, status: *mut c_int) -> i32;
}

/// Regular expressions, as `NSRegularExpression` in the app has them.
pub struct Regex(*mut c_void);
// SAFETY: one that is shared is only cloned, which the library allows.
unsafe impl Send for Regex {}
unsafe impl Sync for Regex {}
impl Drop for Regex {
    fn drop(&mut self) {
        // SAFETY: opened or cloned, closed once.
        unsafe { uregex_close(self.0) }
    }
}
impl Regex {
    pub fn new(p: &str) -> Option<Regex> {
        let (p, mut s) = (p.encode_utf16().collect::<Vec<_>>(), 0);
        // SAFETY: it copies the pattern.
        let r = Regex(unsafe { uregex_open(p.as_ptr(), p.len() as i32, 0, null_mut(), &mut s) });
        (s <= 0).then_some(r)
    }
    /// For another thread.
    pub fn copy(&self) -> Regex {
        let mut s = 0;
        // SAFETY: plain call.
        Regex(unsafe { uregex_clone(self.0, &mut s) })
    }
    /// Each match, and the first of its groups that took part.
    pub fn all(&self, text: &[u16]) -> Vec<(Range<usize>, usize, Range<usize>)> {
        let (mut s, mut found) = (0, vec![]);
        // SAFETY: the text is there until the last call that reads it.
        unsafe {
            uregex_setText(self.0, text.as_ptr(), text.len() as i32, &mut s);
            let groups = uregex_groupCount(self.0, &mut s);
            let mut part = |g| (uregex_start(self.0, g, &mut s).max(0) as usize)..(uregex_end(self.0, g, &mut s).max(0) as usize);
            let mut s = 0;
            while s <= 0 && uregex_findNext(self.0, &mut s) != 0 {
                if let Some(g) = (1..=groups).find(|g| part(*g).end > 0 && !part(*g).is_empty()) {
                    found.push((part(0), g as usize - 1, part(g)));
                }
            }
        }
        found
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_change_is_told() {
        unsafe extern "C" {
            fn notify_post(name: *const c_char) -> u32;
        }
        let name = std::ffi::CString::new(format!("dev.carterm.test.{}", crate::sys::uuid())).unwrap();
        let mut n = Network::of(&name).unwrap();
        // SAFETY: one entry; a name of our own.
        let fd = n.fd;
        let told = |ms| unsafe { libc::poll(&mut libc::pollfd { fd, events: libc::POLLIN, revents: 0 }, 1, ms) } == 1;
        assert!(!told(50));
        for _ in 0..2 {
            unsafe { notify_post(name.as_ptr()) };
            assert!(told(2000));
            n.seen();
            assert!(!told(50));
        }
        assert!(Network::watch().is_some());
    }
}

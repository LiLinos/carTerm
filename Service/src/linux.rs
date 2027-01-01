//! What only Linux does so; `mac.rs` has the same for macOS.
pub use crate::plain::{Regex, sha1, sha256};
pub use crate::unix::*;
use std::ffi::{CStr, OsStr, c_int};
use std::fs;
use std::io;
use std::mem::{size_of, zeroed};
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// To that name's program over TLS, for a line to another service (§23.14): the system's own
/// `openssl` as a pipe, which checks the certificate and the name. We bring no TLS along (§2).
pub fn secure(host: &str, port: &str, _: i32) -> io::Result<OwnedFd> {
    let sound = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b".-".contains(&b));
    if !sound(host) || !sound(port) {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let (ours, its) = UnixStream::pair()?;
    let mut c = std::process::Command::new("openssl");
    c.args(["s_client", "-quiet", "-no_ign_eof", "-verify_return_error", "-verify_hostname", host, "-servername", host, "-connect", &format!("{host}:{port}")]);
    c.stdin(OwnedFd::from(its.try_clone()?)).stdout(OwnedFd::from(its)).stderr(std::process::Stdio::null());
    let mut child = crate::pty::alone(|| c.spawn()).map_err(|_| io::Error::new(io::ErrorKind::Unsupported, "there is no openssl here to connect with"))?;
    std::thread::spawn(move || _ = child.wait());
    Ok(ours.into())
}

/// To where whoever started us has sent it.
pub fn log(s: &str, bad: bool) {
    eprintln!("{} {}{s}", crate::term::milliseconds() / 1000, if bad { "! " } else { "" });
}

pub fn random(b: &mut [u8]) {
    for c in b.chunks_mut(256) {
        // SAFETY: room for as much; up to 256 bytes come whole.
        let n = unsafe { libc::getrandom(c.as_mut_ptr().cast(), c.len(), 0) };
        assert_eq!(n, c.len() as isize, "random numbers");
    }
}

/// Whether whoever is at the other end is this user.
pub fn is_ours(s: &UnixStream) -> bool {
    // SAFETY: filled in when it succeeds, as large as is said.
    unsafe {
        let mut c: libc::ucred = zeroed();
        let mut size = size_of::<libc::ucred>() as libc::socklen_t;
        libc::getsockopt(s.as_raw_fd(), libc::SOL_SOCKET, libc::SO_PEERCRED, (&raw mut c).cast(), &mut size) == 0 && c.uid == libc::getuid()
    }
}

/// Memory without a name, `size` bytes.
pub fn memory(size: usize) -> io::Result<OwnedFd> {
    // SAFETY: plain calls; the descriptor is ours.
    unsafe {
        let fd = libc::memfd_create(c"carterm".as_ptr(), libc::MFD_CLOEXEC);
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        let fd = OwnedFd::from_raw_fd(fd);
        if libc::ftruncate(fd.as_raw_fd(), size as libc::off_t) != 0 { Err(io::Error::last_os_error()) } else { Ok(fd) }
    }
}

pub fn hostname() -> String {
    fs::read_to_string("/proc/sys/kernel/hostname").unwrap_or_default().trim().into()
}

/// A server does not go to sleep for our sake, nor do we keep one awake.
pub fn is_plugged_in() -> bool {
    false
}
pub fn stay_awake(_: bool) {}

/// `fd` can be read after every change of the network: an address that comes or goes.
pub struct Network {
    pub fd: c_int,
    _own: OwnedFd,
}
impl Network {
    pub fn watch() -> Option<Network> {
        // SAFETY: plain calls; the descriptor is ours.
        unsafe {
            let fd = libc::socket(libc::AF_NETLINK, libc::SOCK_RAW | libc::SOCK_CLOEXEC | libc::SOCK_NONBLOCK, libc::NETLINK_ROUTE);
            if fd < 0 {
                return None;
            }
            let own = OwnedFd::from_raw_fd(fd);
            let mut a: libc::sockaddr_nl = zeroed();
            a.nl_family = libc::AF_NETLINK as _;
            a.nl_groups = (libc::RTMGRP_LINK | libc::RTMGRP_IPV4_IFADDR | libc::RTMGRP_IPV6_IFADDR) as u32;
            (libc::bind(fd, (&raw const a).cast(), size_of::<libc::sockaddr_nl>() as u32) == 0).then_some(Network { fd, _own: own })
        }
    }
    /// Once it can be read.
    pub fn seen(&mut self) {
        let mut b = [0u8; 8192];
        // SAFETY: room for as much.
        while unsafe { libc::read(self.fd, b.as_mut_ptr().cast(), b.len()) } > 0 {}
    }
}

fn of(pid: i32, what: &str) -> Option<Vec<u8>> {
    fs::read(format!("/proc/{pid}/{what}")).ok()
}
fn link(pid: i32, what: &str) -> Option<String> {
    Some(fs::read_link(format!("/proc/{pid}/{what}")).ok()?.to_string_lossy().into_owned())
}
pub fn name(pid: i32) -> Option<String> {
    of(pid, "comm").map(|b| String::from_utf8_lossy(&b).trim_end().to_string()).filter(|n| !n.is_empty())
}
pub fn path(pid: i32) -> Option<String> {
    // After an update of the program, " (deleted)" is written behind it.
    link(pid, "exe").map(|p| p.trim_end_matches(" (deleted)").to_string())
}
pub fn directory(pid: i32) -> Option<String> {
    link(pid, "cwd")
}
/// Its command line; empty when it cannot be read.
pub fn arguments(pid: i32) -> Vec<String> {
    let b = of(pid, "cmdline").unwrap_or_default();
    let b = b.strip_suffix(&[0]).unwrap_or(&b);
    if b.is_empty() { vec![] } else { b.split(|c| *c == 0).map(|w| String::from_utf8_lossy(w).into_owned()).collect() }
}
pub fn environment(pid: i32, name: &str) -> Option<String> {
    of(pid, "environ")?.split(|c| *c == 0).find_map(|w| w.strip_prefix(name.as_bytes())?.strip_prefix(b"=")).map(|v| String::from_utf8_lossy(v).into_owned())
}

/// Owner, permissions, access lists and extended attributes of a file for another one.
pub fn copy_attributes(from: &CStr, to: &CStr) -> bool {
    let (Ok(f), Ok(t)) = (fs::metadata(Path::new(OsStr::from_bytes(from.to_bytes()))), fs::metadata(Path::new(OsStr::from_bytes(to.to_bytes())))) else { return false };
    // SAFETY: all end with a zero, and there is room for as much as is said.
    unsafe {
        if (f.uid(), f.gid()) != (t.uid(), t.gid()) && libc::chown(to.as_ptr(), f.uid(), f.gid()) != 0 || libc::chmod(to.as_ptr(), f.mode() & 0o7777) != 0 {
            return false;
        }
        // Access lists are among them.
        let mut names = vec![0u8; 64 << 10];
        let n = libc::listxattr(from.as_ptr(), names.as_mut_ptr().cast(), names.len());
        if n < 0 {
            return io::Error::last_os_error().raw_os_error() == Some(libc::ENOTSUP);
        }
        names[..n as usize].split_inclusive(|c| *c == 0).all(|name| {
            let mut v = vec![0u8; 64 << 10];
            let name = name.as_ptr().cast();
            let n = libc::getxattr(from.as_ptr(), name, v.as_mut_ptr().cast(), v.len());
            n >= 0 && (libc::setxattr(to.as_ptr(), name, v.as_ptr().cast(), n as usize, 0) == 0 || {
                // Given to every file there: it may have the same by itself.
                let mut w = vec![0u8; 64 << 10];
                let m = libc::getxattr(to.as_ptr(), name, w.as_mut_ptr().cast(), w.len());
                m == n && v[..n as usize] == w[..n as usize]
            })
        })
    }
}
pub fn children(pid: i32) -> Vec<i32> {
    let threads = fs::read_dir(format!("/proc/{pid}/task")).into_iter().flatten().flatten();
    threads.filter_map(|t| fs::read_to_string(t.path().join("children")).ok()).flat_map(|s| s.split_whitespace().filter_map(|n| n.parse().ok()).collect::<Vec<_>>()).collect()
}
/// Who has started it.
pub fn parent(pid: i32) -> Option<i32> {
    number(pid, 1).map(|p| p as i32).filter(|p| *p > 0)
}
/// One of the numbers in its `stat`, counted from after its name: that, in brackets, may have
/// anything in it.
fn number(pid: i32, n: usize) -> Option<u64> {
    String::from_utf8_lossy(&of(pid, "stat")?).rsplit_once(") ")?.1.split(' ').nth(n)?.parse().ok()
}
/// When it began.
pub fn since(pid: i32) -> Option<SystemTime> {
    let boot: u64 = fs::read_to_string("/proc/stat").ok()?.lines().find_map(|l| l.strip_prefix("btime "))?.trim().parse().ok()?;
    // SAFETY: plain call.
    let ticks = unsafe { libc::sysconf(libc::_SC_CLK_TCK) }.max(1) as u64;
    Some(UNIX_EPOCH + Duration::from_secs(boot + number(pid, 19)? / ticks))
}
/// The terminal it belongs to.
pub fn tty(pid: i32) -> Option<String> {
    let n = u32::try_from(number(pid, 4)?).ok()?;
    let (major, minor) = (n >> 8 & 0xfff, n & 0xff | n >> 12 & 0xfff00);
    (136..144).contains(&major).then(|| format!("/dev/pts/{}", (major - 136) << 20 | minor))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_a_process_is() {
        let me = std::process::id() as i32;
        let mut c = std::process::Command::new("sleep").arg("5").spawn().unwrap();
        assert!(children(me).contains(&(c.id() as i32)));
        assert_eq!((name(me).is_some(), arguments(me).is_empty()), (true, false));
        assert!(path(me).is_some_and(|p| p.starts_with('/')));
        c.kill().unwrap();
        c.wait().unwrap();
    }
    #[test]
    fn the_network_is_watched() {
        let mut n = Network::watch().unwrap();
        // Nothing to read, and no wait for it.
        n.seen();
    }
}

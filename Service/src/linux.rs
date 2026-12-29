//! What only Linux does so; `mac.rs` has the same for macOS.
use std::ffi::{CStr, OsStr, c_int};
use std::fs;
use std::io;
use std::mem::{size_of, zeroed};
use std::ops::Range;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::sync::Arc;

/// To where whoever started us has sent it.
pub fn log(s: &str, bad: bool) {
    eprintln!("{} {}{s}", crate::term::milliseconds() / 1000, if bad { "! " } else { "" });
}

/// The message, a one, zeros, and its length in bits, in blocks of 64 bytes.
fn blocks(b: &[u8]) -> Vec<[u32; 16]> {
    let mut m = b.to_vec();
    m.push(0x80);
    m.resize((m.len() + 8).next_multiple_of(64) - 8, 0);
    m.extend((b.len() as u64 * 8).to_be_bytes());
    m.chunks(64).map(|c| std::array::from_fn(|i| u32::from_be_bytes(c[4 * i..4 * i + 4].try_into().unwrap()))).collect()
}
fn bytes<const W: usize, const N: usize>(h: [u32; W]) -> [u8; N] {
    std::array::from_fn(|i| h[i / 4].to_be_bytes()[i % 4])
}
/// FIPS 180-4, §6.1.2.
pub fn sha1(b: &[u8]) -> [u8; 20] {
    let mut h = [0x67452301u32, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0];
    for m in blocks(b) {
        let mut w = [0; 80];
        w[..16].copy_from_slice(&m);
        for t in 16..80 {
            w[t] = (w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16]).rotate_left(1);
        }
        let [mut a, mut b, mut c, mut d, mut e] = h;
        for (t, w) in w.iter().enumerate() {
            let (f, k) = match t / 20 {
                0 => (b & c | !b & d, 0x5a827999),
                1 => (b ^ c ^ d, 0x6ed9eba1),
                2 => (b & c | b & d | c & d, 0x8f1bbcdc),
                _ => (b ^ c ^ d, 0xca62c1d6u32),
            };
            let n = a.rotate_left(5).wrapping_add(f).wrapping_add(e).wrapping_add(k).wrapping_add(*w);
            (e, d, c, b, a) = (d, c, b.rotate_left(30), a, n);
        }
        for (h, n) in h.iter_mut().zip([a, b, c, d, e]) {
            *h = h.wrapping_add(n);
        }
    }
    bytes(h)
}
/// The first 32 bits after the point of the `root`th root of each of the first primes: that is
/// what the constants are.
fn primes<const N: usize>(root: u32) -> [u32; N] {
    let mut all = (2u128..).filter(|n| (2..*n).take_while(|d| d * d <= *n).all(|d| n % d != 0));
    std::array::from_fn(|_| {
        let p = all.next().unwrap();
        // The largest number whose power is no more than the prime, moved up by 32 bits each time.
        let (mut low, mut high) = (0u128, 1 << 40);
        while high - low > 1 {
            let m = (low + high) / 2;
            if m.pow(root) <= p << (32 * root) { low = m } else { high = m }
        }
        low as u32
    })
}
/// FIPS 180-4, §6.2.2.
pub fn sha256(b: &[u8]) -> [u8; 32] {
    static K: std::sync::OnceLock<([u32; 64], [u32; 8])> = std::sync::OnceLock::new();
    let (k, mut h) = *K.get_or_init(|| (primes(3), primes(2)));
    for m in blocks(b) {
        let mut w = [0u32; 64];
        w[..16].copy_from_slice(&m);
        for t in 16..64 {
            let (x, y) = (w[t - 15], w[t - 2]);
            let s0 = x.rotate_right(7) ^ x.rotate_right(18) ^ x >> 3;
            let s1 = y.rotate_right(17) ^ y.rotate_right(19) ^ y >> 10;
            w[t] = w[t - 16].wrapping_add(s0).wrapping_add(w[t - 7]).wrapping_add(s1);
        }
        let mut v = h;
        for t in 0..64 {
            let [a, b, c, d, e, f, g, i] = v;
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let x = i.wrapping_add(s1).wrapping_add(e & f ^ !e & g).wrapping_add(k[t]).wrapping_add(w[t]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let y = s0.wrapping_add(a & b ^ a & c ^ b & c);
            v = [x.wrapping_add(y), a, b, c, d.wrapping_add(x), e, f, g];
        }
        for (h, n) in h.iter_mut().zip(v) {
            *h = h.wrapping_add(n);
        }
    }
    bytes(h)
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
    pub fn seen(&self) {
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
/// The terminal it belongs to.
pub fn tty(pid: i32) -> Option<String> {
    let s = String::from_utf8_lossy(&of(pid, "stat")?).into_owned();
    // Its name, in brackets, may have anything in it.
    let n: u32 = s.rsplit_once(") ")?.1.split(' ').nth(4)?.parse().ok()?;
    let (major, minor) = (n >> 8 & 0xfff, n & 0xff | n >> 12 & 0xfff00);
    (136..144).contains(&major).then(|| format!("/dev/pts/{}", (major - 136) << 20 | minor))
}

/// Regular expressions, as `NSRegularExpression` in the app has them: `tests/colour.json` is
/// what the app makes of the same.
pub struct Regex(Arc<fancy_regex::Regex>);
impl Regex {
    pub fn new(p: &str) -> Option<Regex> {
        fancy_regex::Regex::new(p).map_err(|e| log(&format!("a rule for colours: {e}"), true)).ok().map(|r| Regex(r.into()))
    }
    pub fn copy(&self) -> Regex {
        Regex(self.0.clone())
    }
    /// Of each match where it is, and the first group in it that is not empty.
    pub fn all(&self, text: &[u16]) -> Vec<(Range<usize>, usize, Range<usize>)> {
        let s = String::from_utf16_lossy(text);
        // Where each letter begins in UTF-16.
        let mut at = vec![0; s.len() + 1];
        let mut n = 0;
        for (i, c) in s.char_indices() {
            at[i] = n;
            n += c.len_utf16();
        }
        at[s.len()] = n;
        let of = |m: fancy_regex::Match| at[m.start()]..at[m.end()];
        // One that gives up on a line leaves the rest of it as it is.
        self.0.captures_iter(&s).map_while(Result::ok).filter_map(|c| {
            let (g, m) = (1..c.len()).find_map(|g| c.get(g).filter(|m| m.start() < m.end()).map(|m| (g, m)))?;
            Some((of(c.get(0)?), g - 1, of(m)))
        }).collect()
    }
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
        let n = Network::watch().unwrap();
        // Nothing to read, and no wait for it.
        n.seen();
    }
    #[test]
    fn long_messages() {
        // FIPS 180-4's own examples: two blocks.
        let b = b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
        assert_eq!(crate::sys::hex(&sha1(b)), "84983e441c3bd26ebaae4aa1f95129e5e54670f1");
        assert_eq!(crate::sys::hex(&sha256(b)), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1");
    }
}

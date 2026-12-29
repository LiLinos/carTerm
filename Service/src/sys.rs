//! What macOS brings along: hashes (CommonCrypto), random numbers, zlib, power, the network.
use std::ffi::{c_char, c_int, c_uint, c_ulong, c_void};
use std::ptr::null_mut;

unsafe extern "C" {
    fn CC_SHA1(p: *const c_void, n: u32, out: *mut u8) -> *mut u8;
    fn CC_SHA256(p: *const c_void, n: u32, out: *mut u8) -> *mut u8;
    fn carterm_plugged_in() -> c_int;
    fn carterm_stay_awake(on: c_int);
    fn notify_register_file_descriptor(name: *const c_char, fd: *mut c_int, flags: c_int, token: *mut c_int) -> u32;
    fn notify_cancel(token: c_int) -> u32;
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
pub fn random<const N: usize>() -> [u8; N] {
    let mut o = [0; N];
    // SAFETY: as above.
    unsafe { libc::arc4random_buf(o.as_mut_ptr().cast(), N) };
    o
}
pub fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}
/// As macOS writes them.
pub fn uuid() -> String {
    let mut b: [u8; 16] = random();
    b[6] = b[6] & 0x0f | 0x40;
    b[8] = b[8] & 0x3f | 0x80;
    let h = hex(&b).to_uppercase();
    [&h[..8], &h[8..12], &h[12..16], &h[16..20], &h[20..]].join("-")
}
pub fn base64(b: &[u8]) -> String {
    const SIGNS: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::new();
    for c in b.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        for i in 0..4 {
            s.push(if i <= c.len() { SIGNS[(n >> (18 - 6 * i)) as usize & 63] as char } else { '=' });
        }
    }
    s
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
    pub fn seen(&self) {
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

#[repr(C)]
struct Stream {
    next_in: *const u8,
    avail_in: c_uint,
    total_in: c_ulong,
    next_out: *mut u8,
    avail_out: c_uint,
    total_out: c_ulong,
    msg: *const c_char,
    state: *mut c_void,
    zalloc: *mut c_void,
    zfree: *mut c_void,
    opaque: *mut c_void,
    data_type: c_int,
    adler: c_ulong,
    reserved: c_ulong,
}
#[link(name = "z")]
unsafe extern "C" {
    fn zlibVersion() -> *const c_char;
    fn deflateInit2_(z: *mut Stream, level: c_int, method: c_int, bits: c_int, memory: c_int, strategy: c_int, version: *const c_char, size: c_int) -> c_int;
    fn deflate(z: *mut Stream, flush: c_int) -> c_int;
    fn deflateEnd(z: *mut Stream) -> c_int;
    fn inflateInit2_(z: *mut Stream, bits: c_int, version: *const c_char, size: c_int) -> c_int;
    fn inflate(z: *mut Stream, flush: c_int) -> c_int;
    fn inflateEnd(z: *mut Stream) -> c_int;
}
const SYNC: c_int = 2;
const FINISH: c_int = 4;

/// zlib without its head and sum (raw deflate). It keeps its address.
pub struct Zip {
    z: Box<Stream>,
    packs: bool,
}
// SAFETY: used by one thread at a time.
unsafe impl Send for Zip {}

impl Zip {
    fn new(packs: bool) -> Zip {
        let mut z = Box::new(Stream {
            next_in: null_mut(), avail_in: 0, total_in: 0, next_out: null_mut(), avail_out: 0, total_out: 0, msg: null_mut(), state: null_mut(),
            zalloc: null_mut(), zfree: null_mut(), opaque: null_mut(), data_type: 0, adler: 0, reserved: 0,
        });
        // SAFETY: the struct is as zlib.h has it, or it says so.
        let r = unsafe {
            let size = size_of::<Stream>() as c_int;
            if packs { deflateInit2_(&mut *z, 6, 8, -15, 8, 0, zlibVersion(), size) } else { inflateInit2_(&mut *z, -15, zlibVersion(), size) }
        };
        assert_eq!(r, 0, "zlib");
        Zip { z, packs }
    }
    /// Everything it makes of `b`; None: not packed so, or longer than `limit`.
    fn run(&mut self, b: &[u8], flush: c_int, limit: usize) -> Option<Vec<u8>> {
        let (mut out, mut piece) = (vec![], [0u8; 16 << 10]);
        self.z.next_in = b.as_ptr();
        self.z.avail_in = b.len() as c_uint;
        loop {
            self.z.next_out = piece.as_mut_ptr();
            self.z.avail_out = piece.len() as c_uint;
            // SAFETY: both ends point to as much as they say.
            let s = unsafe { if self.packs { deflate(&mut *self.z, flush) } else { inflate(&mut *self.z, flush) } };
            let n = piece.len() - self.z.avail_out as usize;
            // -5: nothing was left to do, the last piece having been exactly full.
            if ![0, 1, -5].contains(&s) || out.len() + n > limit {
                return None;
            }
            out.extend(&piece[..n]);
            if n < piece.len() || s != 0 {
                return (self.z.avail_in == 0).then_some(out);
            }
        }
    }
}
impl Drop for Zip {
    fn drop(&mut self) {
        // SAFETY: begun in `new`.
        unsafe { if self.packs { deflateEnd(&mut *self.z) } else { inflateEnd(&mut *self.z) } };
    }
}

/// One after the other with those before in mind (RFC 7692): what a terminal prints repeats itself.
pub struct Packer(Zip);
impl Packer {
    pub fn new() -> Packer {
        Packer(Zip::new(true))
    }
    pub fn pack(&mut self, b: &[u8]) -> Vec<u8> {
        let mut d = self.0.run(b, SYNC, usize::MAX).expect("anything can be packed");
        d.truncate(d.len().saturating_sub(4));
        d
    }
}
pub fn packed(b: &[u8]) -> Vec<u8> {
    Zip::new(true).run(b, FINISH, usize::MAX).expect("anything can be packed")
}
/// Of a message that was packed by itself.
pub fn unpacked(b: &[u8], limit: usize) -> Option<Vec<u8>> {
    Zip::new(false).run(&[b, &[0, 0, 0xff, 0xff]].concat(), SYNC, limit)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hashes_and_signs() {
        assert_eq!(hex(&sha1(b"abc")), "a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(hex(&sha256(b"abc")), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(["", "f", "fo", "foo", "foob"].map(|s| base64(s.as_bytes())), ["", "Zg==", "Zm8=", "Zm9v", "Zm9vYg=="]);
        let u = uuid();
        assert!(u.len() == 36 && u.as_bytes()[14] == b'4' && u != uuid(), "{u}");
    }

    /// RFC 7692 §7.2.3: the examples, both ways.
    #[test]
    fn packs() {
        let hello = [0xf2, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00];
        assert_eq!(unpacked(&hello, 5), Some(b"Hello".to_vec()));
        assert_eq!(unpacked(&hello, 4), None);
        let mut p = Packer::new();
        assert_eq!(p.pack(b"Hello"), hello);
        assert_eq!(p.pack(b"Hello"), [0xf2, 0x00, 0x11, 0x00, 0x00]);
        // Longer than a piece, exactly a piece, and what does not get smaller.
        for d in [vec![65; 100_000], vec![0; 16 << 10], random::<70_000>().to_vec()] {
            assert_eq!(unpacked(&Packer::new().pack(&d), 1 << 20), Some(d));
        }
        assert_eq!(unpacked(&[0xff, 0xff, 0xff], 100), None);
        assert!(packed(&[7; 5000]).len() < 50);
    }
    #[test]
    fn a_change_is_told() {
        unsafe extern "C" {
            fn notify_post(name: *const c_char) -> u32;
        }
        let name = std::ffi::CString::new(format!("dev.carterm.test.{}", uuid())).unwrap();
        let n = Network::of(&name).unwrap();
        // SAFETY: one entry; a name of our own.
        let told = |ms| unsafe { libc::poll(&mut libc::pollfd { fd: n.fd, events: libc::POLLIN, revents: 0 }, 1, ms) } == 1;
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

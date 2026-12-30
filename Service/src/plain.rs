//! What macOS brings along and other systems do not: `linux.rs` and `windows/os.rs` have it from
//! here.
use crate::os::log;
use std::ops::Range;
use std::sync::Arc;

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
    fn long_messages() {
        // FIPS 180-4's own examples: two blocks.
        let b = b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
        assert_eq!(crate::sys::hex(&sha1(b)), "84983e441c3bd26ebaae4aa1f95129e5e54670f1");
        assert_eq!(crate::sys::hex(&sha256(b)), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1");
    }
}

//! An address as a QR code for the terminal (technical-design.md §23.12): bytes, correction
//! level L, versions 1 to 6, which hold 134 of them (ISO/IEC 18004).

/// Of each version: how many bytes hold data, and correction in each block; blocks.
const KINDS: [(usize, usize, usize); 6] = [(19, 7, 1), (34, 10, 1), (55, 15, 1), (80, 20, 1), (108, 26, 1), (136, 18, 2)];

/// Rows of what is dark; None: too long.
pub fn code(text: &str) -> Option<Vec<Vec<bool>>> {
    let version = KINDS.iter().position(|(n, ..)| text.len() + 2 <= *n)?;
    let (n, correction, blocks) = KINDS[version];
    // Bytes, so many; and padding.
    let mut bits: Vec<bool> = vec![];
    let mut add = |v: usize, n: usize| bits.extend((0..n).rev().map(|i| v >> i & 1 == 1));
    add(4, 4);
    add(text.len(), 8);
    text.bytes().for_each(|b| add(b as usize, 8));
    add(0, 4);
    let mut data: Vec<u8> = bits.chunks(8).map(|c| c.iter().fold(0, |v, b| v << 1 | *b as u8)).collect();
    while data.len() < n {
        data.push(if (n - data.len()) % 2 == (n - (text.len() + 2)) % 2 { 0xec } else { 0x11 });
    }
    // The blocks one byte of each after the other, then their corrections.
    let parts: Vec<_> = data.chunks(n / blocks).map(|d| (d.to_vec(), corrected(d, correction))).collect();
    let mut all = vec![];
    (0..n / blocks).for_each(|i| all.extend(parts.iter().map(|p| p.0[i])));
    (0..correction).for_each(|i| all.extend(parts.iter().map(|p| p.1[i])));

    let mut g = Grid { size: 21 + 4 * version, dark: vec![], fixed: vec![] };
    (g.dark, g.fixed) = (vec![vec![false; g.size]; g.size], vec![vec![false; g.size]; g.size]);
    g.frame(version);
    g.fill(&all);
    // The mask that a camera has the least trouble with.
    (0..8).map(|m| g.masked(m)).min_by_key(|d| trouble(d))
}

/// What Reed and Solomon add to them.
fn corrected(data: &[u8], n: usize) -> Vec<u8> {
    let times = |a: u8, b: u8| (0..8).rev().fold(0u8, |v, i| (v << 1) ^ ((v >> 7) * 0x1d) ^ ((b >> i & 1) * a));
    let (mut by, mut root) = (vec![0u8; n], 1u8);
    by[n - 1] = 1;
    for _ in 0..n {
        for i in 0..n {
            by[i] = times(by[i], root) ^ by.get(i + 1).copied().unwrap_or(0);
        }
        root = times(root, 2);
    }
    let mut rest = vec![0u8; n];
    for d in data {
        let f = d ^ rest.remove(0);
        rest.push(0);
        rest.iter_mut().zip(&by).for_each(|(r, b)| *r ^= times(*b, f));
    }
    rest
}

struct Grid {
    size: usize,
    dark: Vec<Vec<bool>>,
    /// Not for data.
    fixed: Vec<Vec<bool>>,
}
impl Grid {
    fn set(&mut self, x: i32, y: i32, dark: bool) {
        if (0..self.size as i32).contains(&x) && (0..self.size as i32).contains(&y) {
            (self.dark[y as usize][x as usize], self.fixed[y as usize][x as usize]) = (dark, true);
        }
    }
    fn frame(&mut self, version: usize) {
        let s = self.size as i32;
        for i in 0..s {
            self.set(6, i, i % 2 == 0);
            self.set(i, 6, i % 2 == 0);
        }
        for (cx, cy) in [(3, 3), (s - 4, 3), (3, s - 4)] {
            for (dx, dy) in (-4..=4).flat_map(|x| (-4..=4).map(move |y| (x, y))) {
                let far = i32::max(i32::abs(dx), i32::abs(dy));
                self.set(cx + dx, cy + dy, far != 2 && far != 4);
            }
        }
        if version > 0 {
            for (dx, dy) in (-2..=2).flat_map(|x| (-2..=2).map(move |y| (x, y))) {
                self.set(s - 7 + dx, s - 7 + dy, i32::max(i32::abs(dx), i32::abs(dy)) != 1);
            }
        }
        // Room for which mask it is.
        self.kind(0);
    }
    /// The correction level and the mask, twice.
    fn kind(&mut self, mask: usize) {
        let (s, v) = (self.size as i32, 1 << 3 | mask);
        let rest = (0..10).fold(v, |r, _| (r << 1) ^ ((r >> 9) * 0x537));
        let b = (v << 10 | rest) ^ 0x5412;
        let on = |i: i32| b >> i & 1 == 1;
        for i in 0..15 {
            let (x, y) = match i { 0..=5 => (8, i), 6 => (8, 7), 7 => (8, 8), 8 => (7, 8), _ => (14 - i, 8) };
            self.set(x, y, on(i));
            let (x, y) = if i < 8 { (s - 1 - i, 8) } else { (8, s - 15 + i) };
            self.set(x, y, on(i));
        }
        self.set(8, s - 8, true);
    }
    /// Up and down in columns of two, from the right.
    fn fill(&mut self, all: &[u8]) {
        let (s, mut i) = (self.size, 0);
        for right in (1..s).rev().step_by(2).map(|r| if r <= 6 { r - 1 } else { r }) {
            for v in 0..s {
                for x in [right, right - 1] {
                    let up = (right + 1) & 2 == 0;
                    let y = if up { s - 1 - v } else { v };
                    if !self.fixed[y][x] && i < all.len() * 8 {
                        self.dark[y][x] = all[i / 8] >> (7 - i % 8) & 1 == 1;
                        i += 1;
                    }
                }
            }
        }
    }
    fn masked(&self, mask: usize) -> Vec<Vec<bool>> {
        let mut g = Grid { size: self.size, dark: self.dark.clone(), fixed: self.fixed.clone() };
        for (y, x) in (0..g.size).flat_map(|y| (0..g.size).map(move |x| (y, x))).filter(|(y, x)| !self.fixed[*y][*x]) {
            g.dark[y][x] ^= match mask {
                0 => (x + y) % 2 == 0,
                1 => y % 2 == 0,
                2 => x % 3 == 0,
                3 => (x + y) % 3 == 0,
                4 => (x / 3 + y / 2) % 2 == 0,
                5 => x * y % 2 + x * y % 3 == 0,
                6 => (x * y % 2 + x * y % 3) % 2 == 0,
                _ => ((x + y) % 2 + x * y % 3) % 2 == 0,
            };
        }
        g.kind(mask);
        g.dark
    }
}

/// Long runs, squares, what looks like a corner, and more of one colour than of the other.
fn trouble(d: &[Vec<bool>]) -> usize {
    let s = d.len();
    let mut n = 0;
    for turned in [false, true] {
        let at = |i: usize, j: usize| if turned { d[j][i] } else { d[i][j] };
        for i in 0..s {
            let mut run = 1;
            for j in 1..=s {
                if j < s && at(i, j) == at(i, j - 1) {
                    run += 1;
                } else {
                    n += if run >= 5 { run - 2 } else { 0 };
                    run = 1;
                }
            }
            let line: Vec<bool> = (0..s).map(|j| at(i, j)).collect();
            const CORNER: [bool; 11] = [true, false, true, true, true, false, true, false, false, false, false];
            n += 40 * line.windows(11).filter(|w| **w == CORNER || w.iter().rev().eq(&CORNER)).count();
        }
    }
    n += 3 * (1..s).flat_map(|y| (1..s).map(move |x| (y, x))).filter(|(y, x)| [d[y - 1][*x], d[*y][x - 1], d[y - 1][x - 1]] == [d[*y][*x]; 3]).count();
    let dark = d.iter().flatten().filter(|b| **b).count();
    n + 10 * ((dark * 20).abs_diff(s * s * 10) / (s * s))
}

/// Two rows in one, dark on white whatever the terminal's colours are, with the margin that
/// cameras need.
pub fn drawn(text: &str) -> Option<String> {
    let d = code(text)?;
    let n = d.len() as i32;
    let at = |x: i32, y: i32| d.get(y as usize).and_then(|r| r.get(x as usize)).copied().unwrap_or(false);
    let row = |y: i32| (-3..n + 3).map(|x| match (at(x, y), at(x, y + 1)) { (true, true) => '█', (true, false) => '▀', (false, true) => '▄', _ => ' ' }).collect::<String>();
    Some((-3..n + 3).step_by(2).map(|y| format!("  \x1b[38;2;0;0;0;48;2;255;255;255m{}\x1b[0m\n", row(y))).collect())
}

#[cfg(test)]
mod tests {
    /// Read back with macOS's own reader once; what those looked like.
    #[test]
    fn codes() {
        let all: Vec<_> = [10, 30, 50, 75, 100, 130].map(|n| "https://nas.tail1234.ts.net:8443/#123456?".repeat(4)[..n].to_string()).into();
        for (i, t) in all.iter().enumerate() {
            let c = super::code(t).unwrap();
            assert_eq!(c.len(), 21 + 4 * i);
            if std::env::var_os("QR").is_some() {
                println!("QR {t}");
                c.iter().for_each(|r| println!("QR {}", r.iter().map(|b| if *b { '#' } else { '.' }).collect::<String>()));
            }
        }
        let b: Vec<u8> = all.iter().flat_map(|t| super::code(t).unwrap().concat()).map(u8::from).collect();
        assert_eq!(crate::sys::hex(&crate::sys::sha256(&b)[..8]), "24d3ba9bed7c2108");
        assert!(super::code(&"x".repeat(135)).is_none());
    }
}

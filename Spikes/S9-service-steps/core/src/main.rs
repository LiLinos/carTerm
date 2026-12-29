//! S9, second experiment: is libghostty-vt fit to be the terminal inside the service?
//! core answers | join <recording>… | cost | picture <recording> <bytes>
mod core;
use crate::core::Core;
use std::time::Instant;

/// "cols rows\n", then what a program wrote.
fn recording(path: &str) -> (u16, u16, Vec<u8>) {
    let b = std::fs::read(path).expect(path);
    let i = b.iter().position(|&c| c == b'\n').unwrap();
    let head = std::str::from_utf8(&b[..i]).unwrap();
    let (c, r) = head.split_once(' ').unwrap();
    (c.parse().unwrap(), r.parse().unwrap(), b[i + 1..].to_vec())
}

fn footprint() -> f64 {
    let o = std::process::Command::new("ps").args(["-o", "rss=", "-p", &std::process::id().to_string()]).output().unwrap();
    String::from_utf8_lossy(&o.stdout).trim().parse::<f64>().unwrap_or(0.0) / 1024.0
}

const LINES: usize = 50_000;
const MODES: &[u16] = &[1, 6, 7, 9, 12, 25, 45, 66, 69, 1000, 1002, 1003, 1004, 1006, 1007, 2004, 2026, 2027, 2031, 2048];

/// All that can be asked of a terminal from outside.
fn state(c: &mut Core) -> Vec<String> {
    c.answers();
    let q: String = MODES.iter().map(|m| format!("\x1b[?{m}$p")).collect::<String>() + "\x1b[4$p\x1b[20$p\x1bP$qr\x1b\\\x1bP$qm\x1b\\\x1b[?u\x1bP$q q\x1b\\";
    let at = c.cursor();
    let text = c.text();
    c.write(q.as_bytes());
    let mut v: Vec<String> = c.answers().split(|&b| b == 0x1b).map(|a| String::from_utf8_lossy(a).into_owned()).collect();
    v.push(format!("cursor {at:?} other screen {} rows {}", c.other_screen(), c.rows()));
    v.extend(text.lines().map(String::from));
    v
}

fn join(paths: &[String]) {
    for path in paths {
        let (cols, rows, b) = recording(path);
        let mut all = Core::new(cols, rows, LINES);
        all.write(&b);
        let want = state(&mut all);
        let (n, mut bad, mut first, mut largest) = (200, 0, None, 0);
        let mut x = 1u64;
        for i in 0..n {
            x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            let cut = if i == 0 { b.len() } else { (x >> 20) as usize % b.len() };
            let mut early = Core::new(cols, rows, LINES);
            early.write(&b[..cut]);
            let p = early.picture();
            let at = (early.cursor(), early.waits());
            largest = largest.max(p.len());
            let mut late = Core::new(cols, rows, LINES);
            late.write(&p);
            late.write(&b[cut..]);
            early.write(&b[cut..]);
            // The one the picture was taken of must not have changed by it either.
            for (who, c) in [("late", &mut late), ("early", &mut early)] {
                let got = state(c);
                if got != want {
                    bad += 1;
                    let i = (0..got.len().max(want.len())).find(|&i| got.get(i) != want.get(i)).unwrap();
                    first.get_or_insert(format!("{who}, cut at {cut} after {:?} (cursor {:?}, waits to wrap: {}): item {i} of {}/{}: {:?} is not {:?}", String::from_utf8_lossy(&b[cut.saturating_sub(24)..cut]), at.0, at.1, got.len(), want.len(), got.get(i), want.get(i)));
                }
            }
        }
        let name = path.rsplit('/').next().unwrap();
        println!("{name:14} {cols}x{rows} {:8} bytes, {n} cuts, {bad} differ; largest picture {largest} bytes  {}", b.len(), first.unwrap_or_default());
    }
}

fn answers() {
    let mut c = Core::new(100, 30, LINES);
    for (what, q) in [("cursor", "abc\x1b[6n"), ("alive", "\x1b[5n"), ("kind", "\x1b[c"), ("kind 2", "\x1b[>c"), ("name", "\x1b[>q"), ("keyboard", "\x1b[?u"), ("mode 2026", "\x1b[?2026$p"), ("foreground", "\x1b]10;?\x1b\\"), ("background", "\x1b]11;?\x1b\\"), ("scheme", "\x1b[?996n"), ("size", "\x1b[18t"), ("terminfo", "\x1bP+q544e\x1b\\"), ("graphics", "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\")] {
        c.write(q.as_bytes());
        println!("{what:11} {:?}", String::from_utf8_lossy(&c.answers()));
    }
}

fn cost() {
    let base = footprint();
    let many: Vec<Core> = (0..100).map(|_| Core::new(120, 40, LINES)).collect();
    println!("100 empty terminals: {:.2} MB each", (footprint() - base) / 100.0);
    drop(many);
    let lines: Vec<u8> = (0..60_000).flat_map(|i| format!("\x1b[32m{i:6}\x1b[0m  src/module/file_{}.swift: warning: variable 'value_{}' was never used; 中文内容\r\n", i % 97, i % 13).into_bytes()).collect();
    for n in [1_000, 10_000, 50_000] {
        let upto = lines.iter().enumerate().filter(|(_, b)| **b == b'\n').nth(n - 1).unwrap().0 + 1;
        let mut c = Core::new(120, 40, LINES);
        let t = Instant::now();
        c.write(&lines[..upto]);
        let (took, m) = (t.elapsed(), c.memory());
        let t = Instant::now();
        c.compress();
        let (z, m2) = (t.elapsed(), c.memory());
        let t = Instant::now();
        let p = c.picture();
        let (d, m3) = (t.elapsed(), c.memory());
        println!("{n:6} lines, {:.1} MB: read in {took:.0?} ({:.0} MB/s); {:.1} MB of memory, compressed {:.1} MB in {z:.0?}; picture {:.1} MB in {d:.1?} (memory then {:.1} MB)", upto as f64 / 1e6, upto as f64 / 1e6 / took.as_secs_f64(), m as f64 / 1e6, m2 as f64 / 1e6, p.len() as f64 / 1e6, m3 as f64 / 1e6);
    }
}

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    match a.first().map(String::as_str) {
        Some("answers") => answers(),
        Some("memory") => {
            // memory <file>…: real text, as if a program had printed it
            for f in &a[1..] {
                let b = std::fs::read(f).unwrap().split(|&c| c == b'\n').collect::<Vec<_>>().join(&b"\r\n"[..]);
                let mut c = Core::new(120, 40, LINES);
                c.write(&b);
                let (m, rows) = (c.memory(), c.rows());
                c.compress();
                println!("{:22} {:4.1} MB, {rows} rows: {:.1} MB, compressed {:.1} MB", f.rsplit('/').next().unwrap(), b.len() as f64 / 1e6, m as f64 / 1e6, c.memory() as f64 / 1e6);
            }
        }
        Some("join") => join(&a[1..]),
        Some("cost") => cost(),
        Some("text") => {
            // text <recording>: what is there after all of it
            let (c, r, b) = recording(&a[1]);
            let mut t = Core::new(c, r, LINES);
            t.write(&b);
            print!("{}", t.text());
        }
        Some("at") => {
            // at <recording> <bytes>: right after the picture, and after each of the next writes
            let (cols, rows, b) = recording(&a[1]);
            let cut: usize = a[2].parse().unwrap();
            let (mut one, mut two) = (Core::new(cols, rows, LINES), Core::new(cols, rows, LINES));
            one.write(&b[..cut]);
            two.write(&one.picture());
            for i in cut..b.len() {
                let (s, t) = (one.text(), two.text());
                if s != t || one.cursor() != two.cursor() {
                    println!("differs {} bytes after the cut, after {:?}; cursors {:?} {:?}", i - cut, String::from_utf8_lossy(&b[cut..i]), one.cursor(), two.cursor());
                    for (l, m) in s.lines().zip(t.lines()).filter(|(l, m)| l != m).take(4) {
                        println!("  {l:?}\n  {m:?}");
                    }
                    break;
                }
                one.write(&b[i..i + 1]);
                two.write(&b[i..i + 1]);
            }
        }
        Some("picture") => {
            use std::io::Write;
            let (c, r, b) = recording(&a[1]);
            let mut t = Core::new(c, r, LINES);
            t.write(&b[..a[2].parse::<usize>().unwrap().min(b.len())]);
            std::io::stdout().write_all(&t.picture()).unwrap();
        }
        _ => eprintln!("core answers | join <recording>… | cost | picture <recording> <bytes>"),
    }
}

//! Pages of a PDF as pictures, where this computer has poppler (technical-design.md §23.13): on a
//! Mac the app draws them itself (`PageFiles.pdf`).
use crate::own::PATH;
use crate::procs;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

pub fn can() -> bool {
    PATH.split(':').any(|d| ["pdftoppm", "pdfinfo"].iter().all(|p| Path::new(d).join(p).is_file()))
}

/// How large each page is, and that one as JPEG; of a later one its own size only.
pub fn page(file: &Path, n: i64) -> Option<(Vec<[i64; 2]>, Vec<u8>)> {
    let own = n.clamp(1, 1 << 20).to_string();
    let last = if n > 1 { &own } else { "2000" };
    let said = procs::output(Command::new("pdfinfo").env("PATH", PATH).env("LC_ALL", "C").args(["-f", &own, "-l", last]).arg(file), Duration::from_secs(10))?;
    let sizes = sizes(&String::from_utf8_lossy(&said));
    let [w, h] = sizes.first()?.map(|n| n as f64);
    let scale = (1800. / w).min(3600. / h);
    let [w, h] = [w, h].map(|n| ((n * scale) as i64).max(1).to_string());
    let mut c = Command::new("pdftoppm");
    c.env("PATH", PATH).args(["-jpeg", "-jpegopt", "quality=86", "-singlefile", "-cropbox", "-f", &own, "-l", &own, "-scale-to-x", &w, "-scale-to-y", &h]).arg(file);
    let b = procs::output(&mut c, Duration::from_secs(20)).filter(|b| b.starts_with(b"\xff\xd8\xff"))?;
    Some((sizes, b))
}

fn sizes(said: &str) -> Vec<[i64; 2]> {
    let mut all: Vec<[i64; 2]> = vec![];
    for l in said.lines() {
        match l.split_whitespace().collect::<Vec<_>>()[..] {
            ["Page", _, "size:", w, "x", h, ..] => {
                let n = |s: &str| s.parse::<f64>().map_or(1, |n| (n as i64).max(1));
                all.push([n(w), n(h)]);
            }
            // It says so after the size, which is that of the sheet as it lies.
            ["Page", _, "rot:", "90" | "270"] => all.iter_mut().last().into_iter().for_each(|s| s.reverse()),
            _ => {}
        }
    }
    all
}

#[cfg(test)]
mod tests {
    #[test]
    fn as_poppler_says_it() {
        let s = "Title:          a size: 1 x 2\nPages:          3\nPage    1 size: 595.276 x 841.89 pts (A4)\nPage    1 rot:  0\nPage    2 size: 612 x 792 pts (letter)\nPage    2 rot:  90\nPage    3 size: 0 x 10 pts\nPage    3 rot:  0\nFile size:      17979 bytes\n";
        assert_eq!(super::sizes(s), [[595, 841], [792, 612], [1, 10]]);
        assert!(super::sizes("Page size:      612 x 792 pts\n").is_empty());
    }
}

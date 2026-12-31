//! What our own program says in its output (`session::show`), taken out of it again. carTerm does
//! that (`ServerPast` in the app), and this Mac's service for a tab on a machine without ssh
//! (technical-design.md §23.13), whose folder and program a page wants to know.
use crate::sys::unpacked;
use serde::{Deserialize, Serialize};

const MARK: &[u8] = b"\x1b]6973;carterm-";
/// Such output begins with this.
pub const FIRST: &str = "\x1b]6973;carterm-front=\x07";
/// Folders have long names; more is not a picture.
const LONGEST: usize = 8192;
const MOST: usize = 64 << 20;

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Marks {
    /// What is in front there, and where, as `Process::said` has it.
    pub front: String,
    /// The beginning of a mark or a picture, until the rest is there.
    cut: Vec<u8>,
    /// In the output up to here is a picture, which stands for all before it.
    pub anew: u64,
}

impl Marks {
    /// The output as a terminal is to get it. With `b` it is `end` bytes long.
    pub fn out_of(&mut self, b: &[u8], end: u64) -> Vec<u8> {
        let mut all = std::mem::take(&mut self.cut);
        all.extend(b);
        let (mut out, mut at) = (vec![], 0);
        loop {
            let rest = &all[at..];
            let Some(i) = rest.windows(MARK.len()).position(|w| w == MARK) else {
                let n = (1..MARK.len()).rev().find(|n| rest.ends_with(&MARK[..*n])).unwrap_or(0);
                out.extend(&rest[..rest.len() - n]);
                at = all.len() - n;
                break;
            };
            out.extend(&rest[..i]);
            at += i;
            let rest = &all[at..];
            let Some(bell) = rest.iter().take(LONGEST).position(|c| *c == 7) else {
                at += if rest.len() < LONGEST { 0 } else { MARK.len() };
                if rest.len() < LONGEST { break } else { continue }
            };
            let said = String::from_utf8_lossy(&rest[MARK.len()..bell]).into_owned();
            let (what, value) = said.split_once('=').unwrap_or_default();
            let mut length = bell + 1;
            if what == "front" {
                self.front = value.into();
            } else if what == "again" && let Ok(n) = value.parse::<usize>() && n <= MOST {
                if rest.len() < length + n {
                    break;
                }
                self.anew = end;
                out.extend(unpacked(&rest[length..length + n], MOST * 4).unwrap_or_default());
                length += n;
            }
            at += length;
        }
        all.drain(..at);
        self.cut = all;
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn takes_marks_out_wherever_they_are_cut() {
        let picture = "\x1bcline\r\n".repeat(900);
        let packed = crate::sys::packed(picture.as_bytes());
        let all = [FIRST.as_bytes(), b"\x1b]6973;carterm-again=new\x07a\x1b[1mb", b"\x1b]6973;carterm-front=/C:/x \xe4\xb8\xad\tping\t7\tping\x1f-t\x07c",
            format!("\x1b]6973;carterm-again={}\x07", packed.len()).as_bytes(), &packed, b"d\x1b]697", b"3;other\x07e\x1b"].concat();
        for by in [1, 2, 7, 64, 1000, all.len()] {
            let (mut m, mut out, mut end) = (Marks::default(), vec![], 0);
            for b in all.chunks(by) {
                end += b.len() as u64;
                out.extend(m.out_of(b, end));
            }
            assert_eq!(String::from_utf8_lossy(&out), format!("a\x1b[1mbc{picture}d\x1b]6973;other\x07e"), "by {by}");
            assert_eq!((m.front.as_str(), m.cut.as_slice()), ("/C:/x 中\tping\t7\tping\x1f-t", &b"\x1b"[..]));
            // Up to the end of the picture, or what came together with that.
            let whole = (all.len() - 1 - "d\x1b]6973;other\x07e".len()) as u64;
            assert!(m.anew >= whole && m.anew < whole + by as u64, "by {by}: {} of {whole}", m.anew);
        }
    }
}

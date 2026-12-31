//! What a tap on a terminal's text may mean: a path with a line, as compilers, linters, grep -n,
//! tracebacks and ls print them (technical-design.md §13, §22.11). `TerminalLink` in the app;
//! `tests/links.json` is what both make of the same.

/// A path as printed, then other readings of it; and the line.
#[derive(Clone, Debug, PartialEq)]
pub enum Link {
    Url,
    Path(Vec<String>, Option<i64>),
}

fn is_separator(c: char) -> bool {
    c.is_whitespace() || "\"'`()[]{}<>|,;=│：，；（）【】「」《》、。“”‘’".contains(c)
}
/// Blank or a box's side, between a row's edge and its text.
fn is_frame(c: char) -> bool {
    c.is_whitespace() || "│┃║|".contains(c)
}
fn width(c: char) -> i64 {
    match c as u32 {
        // Belongs to the one before.
        0x300..=0x36f | 0x200d | 0xfe00..=0xfe0f => 0,
        0x1100..=0x115f | 0x2e80..=0x303e | 0x3041..=0x4dbf | 0x4e00..=0x9fff | 0xa000..=0xa4cf | 0xac00..=0xd7a3 | 0xf900..=0xfaff | 0xfe30..=0xfe4f | 0xff00..=0xff60
        | 0xffe0..=0xffe6 | 0x1f300..=0x1f64f | 0x1f900..=0x1f9ff | 0x20000..=0x3fffd => 2,
        _ => 1,
    }
}
fn at_cell(column: i64, row: &[char]) -> Option<usize> {
    let mut cell = 0;
    row.iter().position(|c| { cell += width(*c); column < cell })
}
fn text(c: &[char]) -> String {
    c.iter().collect()
}
/// The word around it.
fn word(row: &[char], i: usize) -> (usize, usize) {
    let (mut a, mut z) = (i, i + 1);
    while a > 0 && !is_separator(row[a - 1]) {
        a -= 1;
    }
    while z < row.len() && !is_separator(row[z]) {
        z += 1;
    }
    (a, z)
}

/// An address of the web around that place.
fn is_in_address(row: &[char], i: usize) -> bool {
    let is_name = |c: char| c.is_ascii_alphanumeric() || "+.-".contains(c);
    let mut from = 0;
    while let Some(n) = (from..row.len().saturating_sub(2)).find(|n| row[*n..].starts_with(&[':', '/', '/'])) {
        let mut a = n;
        while a > from && is_name(row[a - 1]) {
            a -= 1;
        }
        while a < n && !row[a].is_ascii_alphabetic() {
            a += 1;
        }
        let z = n + 3 + row[n + 3..].iter().take_while(|c| !c.is_whitespace() && !"\"'<>`".contains(**c)).count();
        if a < n && z > n + 3 && (a..z).contains(&i) {
            return true;
        }
        from = z;
    }
    false
}
fn is_address(w: &str) -> bool {
    w.split_once("://").is_some_and(|(s, _)| s.starts_with(|c: char| c.is_ascii_alphabetic()) && s.chars().all(|c| c.is_ascii_alphanumeric() || "+.-".contains(c)))
}

/// Digits at the beginning, and what follows them.
fn number(s: &str) -> Option<(i64, &str)> {
    let n = s.bytes().take_while(u8::is_ascii_digit).count();
    Some((s[..n].parse().ok()?, &s[n..]))
}

fn unescaped(s: &str) -> String {
    let (b, mut out, mut i) = (s.as_bytes(), vec![], 0);
    while i < b.len() {
        let of = (b[i] == b'%').then(|| s.get(i + 1..i + 3)).flatten().and_then(|h| u8::from_str_radix(h, 16).ok());
        out.push(of.unwrap_or(b[i]));
        i += if of.is_some() { 3 } else { 1 };
    }
    String::from_utf8_lossy(&out).into_owned()
}

pub fn parse(w: &str, after: &str) -> Option<Link> {
    if let Some(rest) = w.strip_prefix("file://") {
        let p = unescaped(&rest[rest.find('/')?..]);
        return Some(Link::Path(vec![p], None));
    }
    if is_address(w) {
        return Some(Link::Url);
    }
    let mut w = w.trim_end_matches(|c| ".,;:!?".contains(c));
    let mut line = None;
    // path:line[:column][:…]
    for (i, _) in w.match_indices(':') {
        if let Some((n, rest)) = number(&w[i + 1..]) && (rest.is_empty() || rest.starts_with(':')) {
            (line, w) = (Some(n), &w[..i]);
            break;
        }
    }
    // path(line,column), and "path", line N
    if line.is_none() {
        let bracket = || {
            let (n, rest) = number(after.strip_prefix('(')?)?;
            let rest = rest.strip_prefix(',').map_or(Some(rest), |r| number(r).map(|n| n.1))?;
            rest.starts_with(')').then_some(n)
        };
        let traceback = || {
            let r = after.strip_prefix('"')?;
            number(r.strip_prefix(',').unwrap_or(r).trim_start_matches(' ').strip_prefix("line ")?).map(|n| n.0)
        };
        line = bracket().or_else(traceback);
    }
    if !looks_like_path(w) {
        return None;
    }
    let mut all = vec![w.to_string()];
    all.extend(w.strip_prefix("a/").or_else(|| w.strip_prefix("b/")).map(String::from));
    Some(Link::Path(all, line))
}

/// Not a number, a flag or bare punctuation; `~user` is left out.
fn looks_like_path(w: &str) -> bool {
    !w.starts_with('-') && w.chars().any(char::is_alphanumeric) && !w.chars().all(|c| c.is_numeric() || c == '.' || c == ':') && (!w.starts_with('~') || w == "~" || w.starts_with("~/"))
}

/// Best first; which of them is there is to be found out.
pub fn readings(rows: &[String], index: usize, column: i64, columns: i64) -> Vec<Link> {
    let all: Vec<Vec<char>> = rows.iter().map(|r| r.chars().collect()).collect();
    let Some(row) = all.get(index) else { return vec![] };
    let Some(i) = at_cell(column, row).filter(|i| !row[*i].is_whitespace()) else { return vec![] };
    if is_in_address(row, i) {
        return vec![Link::Url];
    }
    if is_separator(row[i]) {
        return vec![];
    }
    let mut out = vec![];
    let mut add = |l: Option<Link>| {
        if let Some(l) = l && !out.contains(&l) {
            out.push(l);
        }
    };
    let (lo, hi) = word(row, i);
    let (own, behind) = (text(&row[lo..hi]), text(&row[hi..]));

    // A row that reaches the right edge was most likely cut there.
    let is_full = |r: &[char]| r.iter().map(|c| width(*c)).sum::<i64>() >= columns - 4;
    let (mut next, mut next_full, mut after) = (String::new(), false, behind.clone());
    if row[hi..].iter().all(|c| is_frame(*c)) {
        next_full = is_full(row);
        for r in &all[index + 1..] {
            let body = &r[r.iter().take_while(|c| is_frame(**c)).count()..];
            let n = body.iter().take_while(|c| !is_separator(**c)).count();
            next += &text(&body[..n]);
            after = text(&body[n..]);
            if n == 0 || !body[n..].iter().all(|c| is_frame(*c)) || !is_full(r) {
                break;
            }
        }
    }
    let (mut before, mut before_full) = (String::new(), false);
    if row[..lo].iter().all(|c| is_frame(*c)) {
        before_full = index > 0 && is_full(&all[index - 1]);
        for k in (0..index).rev() {
            // Further up, only over rows that were cut.
            if k + 1 < index && !is_full(&all[k]) {
                break;
            }
            let body = &all[k][..all[k].iter().rposition(|c| !is_frame(*c)).map_or(0, |p| p + 1)];
            let n = body.iter().rev().take_while(|c| !is_separator(**c)).count();
            before = text(&body[body.len() - n..]) + &before;
            if n == 0 || !body[..body.len() - n].iter().all(|c| is_frame(*c)) {
                break;
            }
        }
    }
    let mut joined = |b: &str, n: &str| {
        let s = format!("{b}{own}{n}");
        add(parse(&s, if n.is_empty() { &behind } else { &after }));
        // `docs/x.md里`: the run of narrow characters around the place.
        let cs: Vec<char> = s.chars().collect();
        let at = b.chars().count() + i - lo;
        let narrow = |c: &char| width(*c) < 2;
        if !narrow(&cs[at]) {
            return;
        }
        let a = at - cs[..at].iter().rev().take_while(|c| narrow(c)).count();
        let z = at + cs[at..].iter().take_while(|c| narrow(c)).count();
        if z - a < cs.len() {
            add(parse(&text(&cs[a..z]), ""));
        }
    };
    joined(if before_full { &before } else { "" }, if next_full { &next } else { "" });
    joined("", "");
    joined(&before, &next);
    joined("", &next);
    joined(&before, "");
    out
}

/// `C:\a`, `\\server\a`, and `/c/a` as Git Bash writes it, the way files of Windows are called here
/// (`os::own`).
fn of_windows(p: &str) -> String {
    let p = p.replace('\\', "/");
    let drive = |d: &u8, rest: usize| format!("/{}:{}", d.to_ascii_uppercase() as char, &p[rest..]);
    match p.as_bytes() {
        [d, b':'] | [d, b':', b'/', ..] | [b'/', d] | [b'/', d, b'/', ..] if d.is_ascii_alphabetic() => drive(d, 2),
        _ => p,
    }
}
/// None: where it starts from is not known. The user's folder tells whether the machine has Windows.
pub fn resolve(path: &str, base: Option<&str>, home: &str) -> Option<String> {
    let own = matches!(home.as_bytes(), [b'/', d, b':', ..] if d.is_ascii_alphabetic()).then(|| of_windows(path));
    let whole = match own.as_deref().unwrap_or(path) {
        "~" => home.into(),
        p if p.starts_with("~/") => format!("{home}{}", &p[1..]),
        p if p.starts_with('/') => p.into(),
        p => format!("{}/{p}", base.filter(|b| b.starts_with('/'))?),
    };
    Some(plain(&whole))
}
/// Without `.`, `..` and empty parts.
pub fn plain(path: &str) -> String {
    let mut parts = vec![];
    for c in path.split('/') {
        match c {
            "" | "." => {}
            ".." => _ = parts.pop(),
            c => parts.push(c),
        }
    }
    format!("/{}", parts.join("/"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    #[test]
    fn as_in_the_app() {
        let all: Vec<Value> = serde_json::from_str(include_str!("../tests/links.json")).unwrap();
        assert!(all.len() > 25);
        for x in all {
            let rows: Vec<String> = serde_json::from_value(x["rows"].clone()).unwrap();
            let got: Vec<String> = readings(&rows, x["index"].as_u64().unwrap() as usize, x["column"].as_i64().unwrap(), x["columns"].as_i64().unwrap()).into_iter().flat_map(|l| match l {
                Link::Url => vec!["url".into()],
                Link::Path(all, n) => all.into_iter().map(|p| format!("{p}{}", n.map_or(String::new(), |n| format!(" @{n}")))).collect(),
            }).collect();
            assert_eq!(serde_json::to_value(&got).unwrap(), x["is"], "{x}");
        }
    }
    #[test]
    fn where_they_are() {
        let r = |p, b| resolve(p, b, "/home/me");
        assert_eq!([r("src/../lib/./a.c", Some("/srv/app")), r("~/n", None), r("~", None), r("/etc//hosts", None), r("../../..", Some("/a")), r("x", None)],
            [Some("/srv/app/lib/a.c".into()), Some("/home/me/n".into()), Some("/home/me".into()), Some("/etc/hosts".into()), Some("/".into()), None]);
        let w = |p| resolve(p, Some("/C:/code"), "/C:/Users/me").unwrap();
        assert_eq!([r"src\main.rs", r"C:\a\..\b", "c:/x", "/d/x", "/d", r"\\nas\a", r"~\n", "/C:/x", "C:x"].map(w),
            ["/C:/code/src/main.rs", "/C:/b", "/C:/x", "/D:/x", "/D:", "/nas/a", "/C:/Users/me/n", "/C:/x", "/C:/code/C:x"]);
        assert_eq!(parse(r"C:\code\a.rs:12:5", ""), Some(Link::Path(vec![r"C:\code\a.rs".into()], Some(12))));
        assert_eq!(parse("file:///tmp/x%20y.txt", ""), Some(Link::Path(vec!["/tmp/x y.txt".into()], None)));
    }
}

//! What a page asks about this computer itself, or another that it gets to, for a service that has
//! no carTerm beside it to ask (technical-design.md §23.7, §23.11): files, what was said before, and what a tap on a terminal's
//! text means. `PageFiles` and `TabPast` in the app do the same on a Mac.
use crate::files::{Files, Part};
use crate::links::{self, Link};
use crate::procs::{Process, Tmux};
use crate::said::Conversation;
use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Default, Deserialize)]
#[serde(default)]
struct Asked {
    t: String,
    n: i64,
    /// It is about the tab, and not only told where that is now.
    tab: Option<String>,
    was: Option<String>,
    path: Option<String>,
    tag: Option<String>,
    from: Option<i64>,
    until: Option<i64>,
    line: Option<i64>,
    page: Option<i64>,
    text: Option<String>,
    crlf: bool,
    over: bool,
    at: Option<Place>,
    before: Option<i64>,
    after: Option<i64>,
    seen: Option<i64>,
    have: Option<i64>,
    not: Vec<String>,
}
/// Where a terminal was tapped, with the rows around it.
#[derive(Deserialize)]
struct Place {
    rows: Vec<String>,
    index: usize,
    /// Of the screen.
    row: i64,
    column: i64,
    columns: i64,
    /// What a link there says.
    link: Option<String>,
}

fn is_path(p: &str) -> bool {
    !p.is_empty() && p.len() <= 4096 && !p.contains('\0')
}

/// `front`: what the tab has in front; `there`: of a tab on another machine only where it is now.
/// With an answer there may be a picture.
pub fn answer(said: &str, front: Option<&Process>, there: Option<&dyn Fn() -> Option<String>>, files: &Files, too_large: &str) -> Option<(Value, Option<Vec<u8>>)> {
    let a: Asked = serde_json::from_str(said).ok()?;
    let tmux = || front.and_then(|f| Tmux::find(f.pid));
    let place = || there.map_or_else(|| tmux().and_then(|t| t.directory(None)).or_else(|| front?.directory()), |f| f());
    let path = a.path.as_deref().filter(|p| is_path(p));
    let (mut v, picture) = match a.t.as_str() {
        "past" => (past(&a, front, tmux), None),
        "folder" => {
            let asks = a.tab.is_some() && a.was.is_none();
            let place = a.tab.as_ref().and_then(|_| place());
            (files.folder(if asks { place.as_deref() } else { path }, place.as_deref(), asks, a.tag.as_deref()), None)
        }
        "file" => {
            let (mut path, mut line) = (path.map(String::from), a.line);
            if let (None, Some(at)) = (&path, &a.at) {
                if let Some((p, l)) = tapped(at, tmux, || there.map_or_else(|| front?.directory(), |f| f()), files) {
                    (path, line) = (Some(p), l);
                }
            }
            match path {
                Some(p) => files.file(&p, a.tag.as_deref(), Part { from: a.from, until: a.until, line, page: a.page }, too_large),
                None => (json!({ "path": "", "why": "missing" }), None),
            }
        }
        "save" => (files.save(path?, a.text.as_deref()?, a.tag.as_deref()?, a.crlf, a.over), None),
        "draft" => {
            files.keep(path?, a.text.as_deref(), a.tag.as_deref().unwrap_or(""));
            return None;
        }
        _ => return None,
    };
    (v["t"], v["n"]) = (if a.t == "save" { "saved" } else { &a.t }.into(), a.n.into());
    Some((v, picture))
}

/// The first that is there of what may be meant, and its line.
fn tapped(at: &Place, tmux: impl Fn() -> Option<Tmux>, own: impl Fn() -> Option<String>, files: &Files) -> Option<(String, Option<i64>)> {
    if at.rows.len() > 40 || at.rows.iter().any(|r| r.chars().count() > 4000) {
        return None;
    }
    let all = match &at.link {
        Some(l) => links::parse(l, "").into_iter().collect(),
        None => links::readings(&at.rows, at.index, at.column, at.columns),
    };
    let all: Vec<(String, Option<i64>)> = all.into_iter().flat_map(|l| match l { Link::Path(all, line) => all.into_iter().map(|p| (p, line)).collect(), Link::Url => vec![] }).collect();
    let relative = all.iter().any(|(p, _)| !p.starts_with(['/', '~']));
    let own = relative.then(own).flatten();
    // In tmux at the pane that was tapped.
    let pane = relative.then(tmux).flatten().and_then(|t| t.directory(Some((at.row, at.column))));
    let bases: Vec<&str> = pane.iter().chain(&own).map(String::as_str).collect();
    let there = |p: &str, b: Option<&str>| links::resolve(p, b, &files.home).filter(|p| files.disk.look(p).is_ok());
    all.iter().find_map(|(p, line)| {
        let found = if bases.is_empty() { there(p, None) } else { bases.iter().find_map(|b| there(p, Some(b))) };
        found.map(|p| (p, *line))
    })
}

/// Of Claude Code and Pi what was said, else what tmux has above its screen.
fn past(a: &Asked, front: Option<&Process>, tmux: impl Fn() -> Option<Tmux>) -> Value {
    let Some(front) = front else { return json!({}) };
    let tmux = tmux();
    if let Some(c) = Conversation::below(front.pid, &a.not).or_else(|| Conversation::below(tmux.as_ref()?.process()?, &a.not)) {
        let p = c.read(a.before, a.after);
        let mut v = p.map_or(json!({}), |p| serde_json::to_value(p).expect("plain values"));
        v["id"] = c.id.into();
        if c.maybe {
            v["maybe"] = true.into();
        }
        return v;
    }
    tmux.and_then(|t| t.rows(a.seen, a.have)).map_or(json!({}), |r| json!({ "rows": r }))
}

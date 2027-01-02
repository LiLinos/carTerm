//! What the programs of a terminal say they are doing (technical-design.md §5.9), one record
//! for each id: `ProgramStatusBoard` in the app.
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const WORKING: i32 = 1;
pub const DONE: i32 = 2;
pub const BLOCKED: i32 = 3;
pub const ERROR: i32 = 4;
const CLEAR: i32 = 5;

/// Numbers as in terminal.h.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Report {
    pub state: i32,
    /// What it waits for: permission (1), an answer (2), a login (3).
    pub kind: i32,
    pub progress: Option<i8>,
    pub says: Option<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Board {
    records: BTreeMap<String, (Report, u64)>,
    order: u64,
    #[serde(default)]
    since: BTreeMap<String, u64>,
}

impl Board {
    pub fn apply(&mut self, id: String, r: Report) {
        if r.state == CLEAR {
            let below = format!("{id}/");
            self.records.retain(|k, _| !id.is_empty() && *k != id && !k.starts_with(&below));
            self.since.retain(|k, _| self.records.contains_key(k));
            return;
        }
        let keep_since = self.records.get(&id).is_some_and(|(old, _)| old.state == r.state);
        if !keep_since || !self.since.contains_key(&id) {
            self.since.insert(id.clone(), crate::term::milliseconds() / 1000);
        }
        self.order += 1;
        self.records.insert(id, (r, self.order));
        if self.records.len() > 256 && let Some(oldest) = self.records.iter().min_by_key(|(_, r)| r.1).map(|(k, _)| k.clone()) {
            self.records.remove(&oldest);
            self.since.remove(&oldest);
        }
    }
    /// The program is gone: what it left finished stays.
    pub fn ended(&mut self) {
        self.records.retain(|_, r| [DONE, ERROR].contains(&r.0.state));
        self.since.retain(|k, _| self.records.contains_key(k));
    }
    /// Somebody looked: what was finished is no longer news.
    pub fn seen(&mut self) {
        self.records.retain(|_, r| ![DONE, ERROR].contains(&r.0.state));
        self.since.retain(|k, _| self.records.contains_key(k));
    }
    /// The most urgent, the latest of equals, with the second it entered that state.
    pub fn top_with_since(&self) -> Option<(&Report, Option<u64>)> {
        let urgency = |s: i32| [0, 2, 1, 4, 3].get(s as usize).copied().unwrap_or(0);
        self.records.iter().max_by_key(|(_, r)| (urgency(r.0.state), r.1)).map(|(k, r)| (&r.0, self.since.get(k).copied()))
    }
    /// The most urgent, the latest of equals.
    pub fn top(&self) -> Option<&Report> {
        self.top_with_since().map(|(r, _)| r)
    }
}

#[cfg(test)]
mod tests {
    use crate::core::Core;
    use crate::status::*;
    use crate::wire::Size;

    #[test]
    fn a_program_says_what_it_does() {
        let mut c = Core::new(Size { cols: 80, rows: 24, width: 0, height: 0 });
        c.write(format!("\x1b]7501;state=working:progress=40\x1b\\\x1b]7501;state=blocked:kind=permission:id=a/b:msg={}\x1b\\\x07\x1b]9;4;1;30\x07", crate::sys::base64("要运行 make 吗".as_bytes())).as_bytes());
        let n = c.news();
        let (top, since) = n.board.top_with_since().unwrap();
        assert_eq!((top.state, top.kind, top.says.as_deref()), (BLOCKED, 1, Some("要运行 make 吗")));
        assert!(since.is_some_and(|s| s > 0));
        assert!(n.bell && n.progress == Some(30), "{} {:?}", n.bell, n.progress);
        // Updating the same id in the same state preserves its `since` timestamp.
        let before = since;
        n.board.apply("a/b".into(), Report { state: BLOCKED, kind: 1, progress: None, says: Some("still waiting".into()) });
        assert_eq!(n.board.top_with_since().unwrap().1, before);
        c.write(b"\x1b]7501;state=clear:id=a\x1b\\\x1b]9;4;0\x07");
        assert_eq!(c.news().board.top().unwrap().state, WORKING);
        assert_eq!(c.news().progress, None);
        c.write(b"\x1b]7501;state=done\x1b\\");
        c.news().board.ended();
        assert_eq!(c.news().board.top().unwrap().state, DONE);
        c.news().board.seen();
        assert!(c.news().board.top().is_none());
    }
}

//! The Macs that use this service (technical-design.md §23.12), and which of them has put it here.

use crate::{own, shell::folder};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::os::unix::fs::DirBuilderExt;
use std::time::{SystemTime, UNIX_EPOCH};
use std::{fs, io};

const DAY: u64 = 86400;

#[derive(Default, Serialize, Deserialize, Clone, PartialEq, Debug)]
#[serde(default)]
pub struct Macs {
    /// Nobody: it was installed here.
    pub by: Option<String>,
    pub macs: BTreeMap<String, Mac>,
}
#[derive(Default, Serialize, Deserialize, Clone, PartialEq, Debug)]
#[serde(default)]
pub struct Mac {
    pub name: String,
    pub seen: u64,
}

pub fn load() -> Macs {
    let mut all: Macs = fs::read(folder().join("macs.json")).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
    all.forget(now());
    all
}
fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}
fn change(f: impl FnOnce(&mut Macs)) -> io::Result<Macs> {
    let (was, mut all) = (load(), load());
    f(&mut all);
    if was != all {
        // It may be the first that is written here.
        fs::DirBuilder::new().recursive(true).mode(0o700).create(folder())?;
        own::write(&folder().join("macs.json"), &serde_json::to_string(&all)?)?;
    }
    Ok(all)
}

pub fn came(id: &str, name: &str) -> io::Result<Macs> { change(|a| a.came(id, name, now())) }
pub fn put_by(id: &str) -> io::Result<Macs> { change(|a| a.by = Some(id.into())) }
/// Whether that one has put it here and nobody else uses it: then it is not wanted any more.
pub fn left(id: &str) -> io::Result<bool> {
    let all = change(|a| { a.macs.remove(id); })?;
    Ok(all.macs.is_empty() && all.by.as_deref() == Some(id))
}

impl Macs {
    fn came(&mut self, id: &str, name: &str, now: u64) {
        let m = self.macs.entry(id.into()).or_default();
        // Not written down each time.
        if m.name != name || m.seen + 3600 < now { *m = Mac { name: name.into(), seen: now } }
    }
    fn forget(&mut self, now: u64) { self.macs.retain(|_, m| m.seen + 90 * DAY > now) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn who_uses_it() {
        let mut a = Macs::default();
        a.came("1", "mbp", 100 * DAY);
        a.came("1", "mbp", 100 * DAY + 9);
        a.came("2", "mini", 150 * DAY);
        assert_eq!((a.macs["1"].seen, a.macs.len()), (100 * DAY, 2));
        a.came("1", "new name", 100 * DAY + 10);
        assert_eq!(a.macs["1"].name, "new name");
        a.forget(191 * DAY);
        assert_eq!(a.macs.keys().collect::<Vec<_>>(), ["2"]);
    }
}

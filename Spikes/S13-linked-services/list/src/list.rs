//! S13, item 2 (technical-design.md §23.14): the list of members, as every service works it
//! out by itself from the records it has. Nobody coordinates, so the answer may depend on
//! nothing but the set of records: not on the order they came in, and not on any clock.
//!
//! A record is signed by the service that made it. Here a name stands for a public key and
//! `by` for a signature that has been checked (item 1 does that with `ssh-keygen -Y`).
use std::collections::{BTreeMap, BTreeSet};

pub type Key = &'static str;

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Record {
    /// The first service of a network.
    Found { by: Key },
    /// `by` lets `key` in. Devices are let in by a service; they sign nothing.
    Add { key: Key, service: bool, by: Key },
    /// `by` takes `key` away, for good. `keep`: of those that `key` has let in, the ones that
    /// stay. Whatever `key` lets in later is not among them.
    Remove { key: Key, keep: BTreeSet<Key>, by: Key },
}

impl Record {
    fn by(&self) -> Key {
        match self {
            Record::Found { by } | Record::Add { by, .. } | Record::Remove { by, .. } => by,
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Members {
    pub members: BTreeSet<Key>,
    pub removed: BTreeSet<Key>,
    /// Let in only by records that do not count: they pair again.
    pub void: BTreeSet<Key>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct List {
    records: BTreeSet<Record>,
    /// Of a service that no record here has let in yet.
    held: BTreeSet<Record>,
}

impl List {
    pub fn records(&self) -> impl Iterator<Item = &Record> {
        self.records.iter()
    }
    pub fn founder(&self) -> Option<Key> {
        self.records.iter().find_map(|r| if let Record::Found { by } = r { Some(*by) } else { None })
    }
    /// Those whose signature is a service's of this network, whatever became of it later.
    fn signers(&self) -> BTreeSet<Key> {
        let mut s: BTreeSet<Key> = self.founder().into_iter().collect();
        loop {
            let n = s.len();
            for r in &self.records {
                if let Record::Add { key, service: true, by } = r && s.contains(by) {
                    s.insert(key);
                }
            }
            if s.len() == n {
                return s;
            }
        }
    }
    /// From whomever it comes: its signature says whose it is. False: it is of another network.
    pub fn take(&mut self, r: Record) -> bool {
        if let Record::Found { by } = &r {
            match self.founder() {
                None => _ = self.records.insert(r),
                Some(f) => return f == *by,
            }
        } else {
            self.held.insert(r);
        }
        loop {
            let s = self.signers();
            let now: Vec<Record> = self.held.iter().filter(|r| s.contains(r.by())).cloned().collect();
            if now.is_empty() {
                return true;
            }
            for r in now {
                self.held.remove(&r);
                self.records.insert(r);
            }
        }
    }

    /// 1. Taking away always counts, and for good: nothing that comes later undoes it.
    /// 2. Letting in counts while the one who did it is in; once that one is taken away, only
    ///    for those the record of taking it away says to keep (every such record, if several).
    /// 3. A member is whoever was let in by a record that counts and has not been taken away.
    pub fn members(&self) -> Members {
        let Some(founder) = self.founder() else { return Members::default() };
        let mut removed = BTreeSet::new();
        let mut keep: BTreeMap<Key, BTreeSet<Key>> = BTreeMap::new();
        for r in &self.records {
            if let Record::Remove { key, keep: k, .. } = r {
                removed.insert(*key);
                keep.entry(key).and_modify(|have| *have = have.intersection(k).copied().collect()).or_insert_with(|| k.clone());
            }
        }
        // From the founder outwards, until nothing more comes in.
        let (mut in_, mut lets) = (BTreeSet::from([founder]), BTreeSet::from([founder]));
        loop {
            let n = in_.len() + lets.len();
            for r in &self.records {
                if let Record::Add { key, service, by } = r && lets.contains(by) && keep.get(by).is_none_or(|k| k.contains(key)) {
                    in_.insert(*key);
                    if *service {
                        lets.insert(*key);
                    }
                }
            }
            if in_.len() + lets.len() == n {
                break;
            }
        }
        let named: BTreeSet<Key> = self.records.iter().filter_map(|r| if let Record::Add { key, .. } = r { Some(*key) } else { None }).collect();
        Members {
            members: in_.difference(&removed).copied().collect(),
            void: named.difference(&in_).filter(|k| !removed.contains(*k)).copied().collect(),
            removed,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Standing {
    Member,
    /// Taken away: it goes on alone, with its own programs and an empty list.
    Removed,
    /// What let it in does not count: it pairs again.
    Void,
}

/// One service, with the list as it knows it.
#[derive(Clone, Debug)]
pub struct Service {
    pub key: Key,
    pub list: List,
}

impl Service {
    pub fn found(key: Key) -> Service {
        let mut list = List::default();
        list.take(Record::Found { by: key });
        Service { key, list }
    }
    /// `from` lets it in, and it begins with that list.
    pub fn join(key: Key, from: &mut Service) -> Service {
        from.add(key, true);
        Service { key, list: from.list.clone() }
    }
    pub fn add(&mut self, key: Key, service: bool) -> Record {
        let r = Record::Add { key, service, by: self.key };
        self.list.take(r.clone());
        r
    }
    pub fn remove(&mut self, key: Key, keep: &[Key]) -> Record {
        let r = Record::Remove { key, keep: keep.iter().copied().collect(), by: self.key };
        self.list.take(r.clone());
        r
    }
    /// Those that `key` has let in, as far as this service knows: what the sheet for taking
    /// it away lists.
    pub fn let_in_by(&self, key: Key) -> BTreeSet<Key> {
        let m = self.list.members().members;
        self.list.records().filter_map(|r| matches!(r, Record::Add { by, .. } if *by == key).then(|| if let Record::Add { key, .. } = r { *key } else { unreachable!() })).filter(|k| m.contains(k)).collect()
    }
    /// Both have everything of the other afterwards.
    pub fn meet(&mut self, other: &mut Service) {
        for r in other.list.records.clone().into_iter().chain(other.list.held.clone()) {
            self.list.take(r);
        }
        for r in self.list.records.clone().into_iter().chain(self.list.held.clone()) {
            other.list.take(r);
        }
    }
    pub fn standing(&self) -> Standing {
        let m = self.list.members();
        if m.members.contains(self.key) { Standing::Member } else if m.removed.contains(self.key) { Standing::Removed } else { Standing::Void }
    }
    pub fn admits(&self, key: Key) -> bool {
        self.list.members().members.contains(key)
    }
}

/// Who keeps a tab (§23.14 “两边说法不一样时”), and one item of the settings or of the list of
/// machines: the one that changed hands, or was changed, more often counts; then the larger id.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Said<T> {
    pub times: u64,
    pub by: Key,
    pub what: T,
}
pub fn settle<T: Ord + Copy>(a: Said<T>, b: Said<T>) -> Said<T> {
    a.max(b)
}

#[cfg(test)]
mod tests;

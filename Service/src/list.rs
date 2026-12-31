//! The list of members of a network of services (technical-design.md §23.14), as every service
//! works it out by itself from the records it has. Nobody coordinates, so the answer depends on
//! nothing but the set of records: not on the order they came in, and not on any clock.
//!
//! A record is signed by the service that made it. Here `K` stands for a public key, and `by` for
//! a signature that has been checked (`link.rs` does that).
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Record<K> {
    /// The first service of a network.
    Found { by: K },
    /// `by` lets `key` in. Devices are let in by a service; they sign nothing.
    Add { key: K, service: bool, by: K },
    /// `by` takes `key` away, for good. `keep`: of those that `key` has let in, the ones that
    /// stay. Whatever `key` lets in later is not among them.
    Remove { key: K, keep: BTreeSet<K>, by: K },
}

impl<K> Record<K> {
    pub fn by(&self) -> &K {
        match self {
            Record::Found { by } | Record::Add { by, .. } | Record::Remove { by, .. } => by,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Members<K> {
    pub members: BTreeSet<K>,
    pub removed: BTreeSet<K>,
    /// Let in only by records that do not count: they pair again.
    pub void: BTreeSet<K>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct List<K> {
    records: BTreeSet<Record<K>>,
    /// Of a service that no record here has let in yet.
    held: BTreeSet<Record<K>>,
}

impl<K> Default for List<K> {
    fn default() -> Self {
        List { records: BTreeSet::new(), held: BTreeSet::new() }
    }
}

impl<K: Ord + Clone> List<K> {
    #[cfg(test)]
    pub fn records(&self) -> impl Iterator<Item = &Record<K>> {
        self.records.iter()
    }
    /// With those that wait for whoever signed them.
    pub fn all(&self) -> impl Iterator<Item = &Record<K>> {
        self.records.iter().chain(&self.held)
    }
    pub fn founder(&self) -> Option<&K> {
        self.records.iter().find_map(|r| if let Record::Found { by } = r { Some(by) } else { None })
    }
    /// Those whose signature is a service's of this network, whatever became of it later.
    fn signers(&self) -> BTreeSet<K> {
        let mut s: BTreeSet<K> = self.founder().cloned().into_iter().collect();
        loop {
            let n = s.len();
            for r in &self.records {
                if let Record::Add { key, service: true, by } = r && s.contains(by) {
                    s.insert(key.clone());
                }
            }
            if s.len() == n {
                return s;
            }
        }
    }
    /// From whomever it comes: its signature says whose it is. False: it is of another network.
    pub fn take(&mut self, r: Record<K>) -> bool {
        if let Record::Found { by } = &r {
            match self.founder() {
                None => _ = self.records.insert(r),
                Some(f) => return f == by,
            }
        } else {
            self.held.insert(r);
        }
        loop {
            let s = self.signers();
            let now: Vec<Record<K>> = self.held.iter().filter(|r| s.contains(r.by())).cloned().collect();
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
    pub fn members(&self) -> Members<K> {
        let none = || Members { members: BTreeSet::new(), removed: BTreeSet::new(), void: BTreeSet::new() };
        let Some(founder) = self.founder() else { return none() };
        let mut removed = BTreeSet::new();
        let mut keep: BTreeMap<&K, BTreeSet<K>> = BTreeMap::new();
        for r in &self.records {
            if let Record::Remove { key, keep: k, .. } = r {
                removed.insert(key.clone());
                keep.entry(key).and_modify(|have| *have = have.intersection(k).cloned().collect()).or_insert_with(|| k.clone());
            }
        }
        // From the founder outwards, until nothing more comes in.
        let (mut in_, mut lets) = (BTreeSet::from([founder.clone()]), BTreeSet::from([founder.clone()]));
        loop {
            let n = in_.len() + lets.len();
            for r in &self.records {
                if let Record::Add { key, service, by } = r && lets.contains(by) && keep.get(by).is_none_or(|k| k.contains(key)) {
                    in_.insert(key.clone());
                    if *service {
                        lets.insert(key.clone());
                    }
                }
            }
            if in_.len() + lets.len() == n {
                break;
            }
        }
        let named: BTreeSet<&K> = self.records.iter().filter_map(|r| if let Record::Add { key, .. } = r { Some(key) } else { None }).collect();
        Members {
            members: in_.difference(&removed).cloned().collect(),
            void: named.into_iter().filter(|k| !in_.contains(*k) && !removed.contains(*k)).cloned().collect(),
            removed,
        }
    }
    /// Those that `key` has let in and that are members: what the sheet for taking it away lists.
    pub fn let_in_by(&self, key: &K) -> BTreeSet<K> {
        let m = self.members().members;
        self.records.iter().filter_map(|r| match r {
            Record::Add { key: k, by, .. } if by == key && m.contains(k) => Some(k.clone()),
            _ => None,
        }).collect()
    }
    /// The members that are services.
    pub fn services(&self) -> BTreeSet<K> {
        let m = self.members().members;
        let said = self.records.iter().filter_map(|r| if let Record::Add { key, service: true, .. } = r { Some(key) } else { None });
        self.founder().into_iter().chain(said).filter(|k| m.contains(*k)).cloned().collect()
    }
}

/// Who keeps a tab (§23.14 “两边说法不一样时”), and what a service says of itself: what changed
/// hands, or was changed, more often counts; then the larger id.
#[cfg(test)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Said<K, T> {
    pub times: u64,
    pub by: K,
    pub what: T,
}
#[cfg(test)]
pub fn settle<K: Ord, T: Ord>(a: Said<K, T>, b: Said<K, T>) -> Said<K, T> {
    a.max(b)
}

/// The fixed cases of S13 (`Spikes/S13-linked-services/list`), as they were run there. Services:
/// mac, nas, pc, mini. Devices: phone, pad, old-phone.
#[cfg(test)]
mod tests {
    use super::*;

    type Key = &'static str;
    type Record = super::Record<Key>;
    type Members = super::Members<Key>;
    type List = super::List<Key>;
    type Said<T> = super::Said<Key, T>;

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    enum Standing {
        Member,
        /// Taken away: it goes on alone, with its own programs and an empty list.
        Removed,
        /// What let it in does not count: it pairs again.
        Void,
    }

    /// One service, with the list as it knows it.
    #[derive(Clone, Debug)]
    struct Service {
        key: Key,
        list: List,
    }

    impl Service {
        fn found(key: Key) -> Service {
            let mut list = List::default();
            list.take(Record::Found { by: key });
            Service { key, list }
        }
        /// `from` lets it in, and it begins with that list.
        fn join(key: Key, from: &mut Service) -> Service {
            from.add(key, true);
            Service { key, list: from.list.clone() }
        }
        fn add(&mut self, key: Key, service: bool) -> Record {
            let r = Record::Add { key, service, by: self.key };
            self.list.take(r.clone());
            r
        }
        fn remove(&mut self, key: Key, keep: &[Key]) -> Record {
            let r = Record::Remove { key, keep: keep.iter().copied().collect(), by: self.key };
            self.list.take(r.clone());
            r
        }
        fn let_in_by(&self, key: Key) -> BTreeSet<Key> {
            self.list.let_in_by(&key)
        }
        /// Both have everything of the other afterwards.
        fn meet(&mut self, other: &mut Service) {
            for r in other.list.records.clone().into_iter().chain(other.list.held.clone()) {
                self.list.take(r);
            }
            for r in self.list.records.clone().into_iter().chain(self.list.held.clone()) {
                other.list.take(r);
            }
        }
        fn standing(&self) -> Standing {
            let m = self.list.members();
            if m.members.contains(self.key) { Standing::Member } else if m.removed.contains(self.key) { Standing::Removed } else { Standing::Void }
        }
        fn admits(&self, key: Key) -> bool {
            self.list.members().members.contains(key)
        }
    }


    fn set(k: &[Key]) -> BTreeSet<Key> {
        k.iter().copied().collect()
    }
    /// mac founds, lets nas and pc in, and the phone and the pad; all three know all of it.
    fn three() -> (Service, Service, Service) {
        let mut mac = Service::found("mac");
        let mut nas = Service::join("nas", &mut mac);
        let mut pc = Service::join("pc", &mut mac);
        mac.add("phone", false);
        nas.add("pad", false);
        mac.meet(&mut nas);
        mac.meet(&mut pc);
        nas.meet(&mut pc);
        (mac, nas, pc)
    }
    fn agree(all: &[&Service]) -> Members {
        let m = all[0].list.members();
        for s in all {
            assert_eq!(s.list.members(), m, "{} sees another list", s.key);
        }
        m
    }
    /// Every order of arrival.
    fn orders(records: &[Record], mut each: impl FnMut(&[Record])) {
        fn go(k: usize, r: &mut Vec<Record>, each: &mut dyn FnMut(&[Record])) {
            if k <= 1 {
                return each(r);
            }
            for i in 0..k {
                go(k - 1, r, each);
                r.swap(if k % 2 == 0 { i } else { 0 }, k - 1);
            }
        }
        go(records.len(), &mut records.to_vec(), &mut each);
    }

    #[test]
    fn one_is_away_and_comes_back() {
        let (mut mac, mut nas, mut pc) = three();
        // pc is switched off. Meanwhile:
        mac.add("old-phone", false);
        nas.remove("pad", &[]);
        mac.meet(&mut nas);
        assert!(pc.admits("pad") && !pc.admits("old-phone"), "it still has the list of before");
        // Back, it reaches only nas.
        pc.meet(&mut nas);
        let m = agree(&[&mac, &nas, &pc]);
        assert_eq!(m.members, set(&["mac", "nas", "pc", "phone", "old-phone"]));
        assert_eq!(m.removed, set(&["pad"]));
    }

    #[test]
    fn two_groups_change_things_apart() {
        let (mut mac, mut nas, mut pc) = three();
        // The Mac is on the road with the phone; nas and pc stay at home.
        let mut mini = Service::join("mini", &mut mac);
        mac.add("old-phone", false);
        nas.add("tv", false);
        pc.remove("phone", &[]);
        nas.meet(&mut pc);
        assert!(mac.admits("phone") && !nas.admits("phone"), "each group goes by what it knows");
        // Home again: one meeting each is enough, in any pairing.
        mac.meet(&mut pc);
        mini.meet(&mut mac);
        nas.meet(&mut pc);
        let m = agree(&[&mac, &nas, &pc, &mini]);
        assert_eq!(m.members, set(&["mac", "nas", "pc", "mini", "pad", "old-phone", "tv"]));
        assert_eq!(m.removed, set(&["phone"]));
    }

    #[test]
    fn one_that_was_taken_away_comes_back() {
        let (mut mac, mut nas, mut pc) = three();
        pc.add("tv", false);
        pc.meet(&mut mac);
        // pc is off. mac takes it away; the sheet lists what pc let in, the user keeps the tv.
        assert_eq!(mac.let_in_by("pc"), set(&["tv"]));
        mac.remove("pc", &["tv"]);
        mac.meet(&mut nas);
        // pc, not knowing, lets a tablet in and takes the pad away.
        pc.add("tablet", false);
        pc.remove("pad", &[]);
        assert_eq!(pc.standing(), Standing::Member);
        pc.meet(&mut nas);
        nas.meet(&mut mac);
        let m = agree(&[&mac, &nas, &pc]);
        assert_eq!(pc.standing(), Standing::Removed, "it learns so and goes on alone");
        assert_eq!(m.members, set(&["mac", "nas", "phone", "tv"]), "what it let in before stays, as the user chose");
        assert_eq!(m.void, set(&["tablet"]), "what it let in afterwards pairs again");
        assert!(m.removed.contains("pad"), "what it took away stays away: taking away always counts");
    }

    #[test]
    fn one_that_was_taken_away_still_tells_a_service_that_has_not_heard() {
        let (mut mac, mut nas, mut pc) = three();
        // pc is stolen. mac takes it away; nas has not heard yet.
        mac.remove("pc", &[]);
        // The thief has pc's key: lets a service of its own in, a device, and takes mac away
        // (keeping nas and pc, which mac let in: else nas would not believe pc any more).
        let mut thief = Service::join("thief", &mut pc);
        pc.add("spy", false);
        pc.remove("mac", &["nas", "pc"]);
        thief.remove("phone", &[]);
        pc.meet(&mut thief);
        pc.meet(&mut nas);
        assert!(nas.admits("spy") && nas.admits("thief") && !nas.admits("mac"), "until it hears, nas believes pc");
        // mac is not a member for nas any more, but its record is signed: nas takes it from anyone.
        nas.meet(&mut mac);
        let m = agree(&[&mac, &nas]);
        assert_eq!(m.members, set(&["nas", "pad"]), "nothing that the thief let in is in");
        assert_eq!(m.void, set(&["thief", "spy"]));
        assert_eq!(m.removed, set(&["pc", "mac", "phone"]), "what it took away is away: mac and the phone pair again");
        assert_eq!(mac.standing(), Standing::Removed);
        // Later, with everybody informed, it can still take away, and still let nothing in.
        pc.remove("nas", &[]);
        pc.add("spy2", false);
        nas.meet(&mut pc);
        assert_eq!(nas.standing(), Standing::Removed);
        assert!(!nas.admits("spy2") && !nas.admits("pc") && !nas.admits("thief"));
    }

    #[test]
    fn two_take_each_other_away() {
        let (mut mac, mut nas, mut pc) = three();
        mac.remove("nas", &["pad"]);
        nas.remove("mac", &[]);
        pc.meet(&mut mac);
        pc.meet(&mut nas);
        mac.meet(&mut nas);
        let m = agree(&[&mac, &nas, &pc]);
        // The worst that can come of it: nas kept nothing of what mac let in, and that is nas
        // itself, pc and the phone; so the pad, which nas let in, has nobody behind it either.
        // The sheet for taking a service away therefore lists what it let in, services ticked to stay.
        assert_eq!((mac.standing(), nas.standing(), pc.standing()), (Standing::Removed, Standing::Removed, Standing::Void));
        assert_eq!(m.members, set(&[]), "{m:?}");
        assert_eq!(m.void, set(&["pad", "pc", "phone"]));
    }

    #[test]
    fn two_take_each_other_away_and_keep_what_the_other_let_in() {
        let (mut mac, mut nas, mut pc) = three();
        let (of_mac, of_nas): (Vec<Key>, Vec<Key>) = (nas.let_in_by("mac").into_iter().collect(), mac.let_in_by("nas").into_iter().collect());
        mac.remove("nas", &of_nas);
        nas.remove("mac", &of_mac);
        pc.meet(&mut mac);
        pc.meet(&mut nas);
        let m = pc.list.members();
        assert_eq!(m.members, set(&["pc", "phone", "pad"]));
        assert_eq!(m.removed, set(&["mac", "nas"]));
    }

    #[test]
    fn the_founder_is_taken_away() {
        let (mut mac, mut nas, mut pc) = three();
        nas.remove("mac", &["nas", "pc", "phone"]);
        mac.meet(&mut nas);
        pc.meet(&mut nas);
        let m = agree(&[&mac, &nas, &pc]);
        assert_eq!(m.members, set(&["nas", "pc", "phone", "pad"]));
        // And they go on letting others in.
        pc.add("tv", false);
        assert!(pc.admits("tv"));
    }

    #[test]
    fn what_a_service_let_in_goes_with_it_or_stays() {
        for keeps in [false, true] {
            let (mut mac, mut nas, mut pc) = three();
            let mut mini = Service::join("mini", &mut pc);
            mini.add("tv", false);
            mini.meet(&mut pc);
            pc.meet(&mut mac);
            mac.remove("pc", if keeps { &["mini"] } else { &[] });
            mac.meet(&mut nas);
            let m = nas.list.members();
            if keeps {
                assert_eq!(m.members, set(&["mac", "nas", "phone", "pad", "mini", "tv"]));
            } else {
                assert_eq!(m.members, set(&["mac", "nas", "phone", "pad"]));
                assert_eq!(m.void, set(&["mini", "tv"]));
            }
        }
    }

    #[test]
    fn let_in_by_two_it_stays_while_one_of_them_does() {
        let (mut mac, mut nas, _) = three();
        nas.add("phone", false);
        mac.meet(&mut nas);
        nas.remove("mac", &["nas", "pc"]);
        assert!(nas.admits("phone") && nas.admits("pc"));
    }

    #[test]
    fn two_that_take_away_the_same_one_keep_what_both_keep() {
        let (mut mac, mut nas, mut pc) = three();
        pc.add("tv", false);
        pc.add("tablet", false);
        pc.meet(&mut mac);
        pc.meet(&mut nas);
        mac.remove("pc", &["tv", "tablet"]);
        nas.remove("pc", &["tv"]);
        mac.meet(&mut nas);
        assert_eq!(agree(&[&mac, &nas]).members, set(&["mac", "nas", "phone", "pad", "tv"]));
    }

    /// The reason why taking away is never undone: could one that is taken away void what was
    /// signed after it, two stolen services would keep each other in.
    #[test]
    fn two_stolen_services_cannot_keep_each_other_in() {
        let (mut mac, mut nas, mut pc) = three();
        // nas and pc are stolen. The user takes pc away on the Mac; the thief answers with nas.
        mac.remove("pc", &[]);
        nas.remove("mac", &[]);
        pc.remove("mac", &[]);
        nas.add("spy", false);
        mac.meet(&mut nas);
        mac.meet(&mut pc);
        let m = mac.list.members();
        assert!(m.removed.contains("pc") && !m.members.contains("pc"), "one honest record is enough, whatever else is signed");
        assert_eq!(mac.standing(), Standing::Removed);
    }

    #[test]
    fn letting_each_other_in_is_no_way_back() {
        let (mut mac, mut nas, mut pc) = three();
        nas.add("pc", true);
        pc.add("nas", true);
        nas.meet(&mut pc);
        mac.meet(&mut nas);
        mac.remove("mac", &[]);
        assert_eq!(mac.list.members().members, set(&[]), "nobody is in by a ring of records alone");
        assert_eq!(mac.list.members().void, set(&["nas", "pc", "phone", "pad"]));
    }

    #[test]
    fn it_is_for_good() {
        let (mut mac, mut nas, _) = three();
        mac.remove("phone", &[]);
        nas.add("phone", false);
        mac.meet(&mut nas);
        assert!(!mac.admits("phone") && !nas.admits("phone"), "with the same key it does not come back");
        nas.add("phone-2", false);
        assert!(nas.admits("phone-2"));
    }

    #[test]
    fn a_device_signs_nothing_and_another_network_is_refused() {
        let (mut mac, ..) = three();
        let before = mac.list.clone();
        mac.list.take(Record::Remove { key: "nas", keep: set(&[]), by: "phone" });
        mac.list.take(Record::Add { key: "spy", service: false, by: "stranger" });
        assert_eq!(mac.list.members(), before.members());
        assert!(!mac.list.take(Record::Found { by: "other" }));
        assert_eq!(mac.list.founder().copied(), Some("mac"));
    }

    #[test]
    fn the_order_of_arrival_does_not_matter() {
        // Everything of the case with the thief, and of the one where two take each other away.
        let mut cases = vec![];
        {
            let (mut mac, mut nas, mut pc) = three();
            mac.remove("pc", &[]);
            let mut thief = Service::join("thief", &mut pc);
            pc.remove("mac", &[]);
            thief.remove("phone", &[]);
            for s in [&mut nas, &mut pc, &mut thief] {
                mac.meet(s);
            }
            cases.push(mac.list);
        }
        {
            let (mut mac, mut nas, mut pc) = three();
            pc.add("tv", false);
            mac.remove("nas", &["pad"]);
            nas.remove("mac", &["pc"]);
            for s in [&mut nas, &mut pc] {
                mac.meet(s);
            }
            cases.push(mac.list);
        }
        for whole in cases {
            let records: Vec<Record> = whole.records().cloned().collect();
            assert!((7..=9).contains(&records.len()), "{}", records.len());
            let (want, mut n) = (whole.members(), 0);
            orders(&records, |r| {
                let mut l = List::default();
                r.iter().for_each(|r| _ = l.take(r.clone()));
                assert_eq!(l.members(), want, "{r:?}");
                n += 1;
            });
            assert_eq!(n, (1..=records.len()).product::<usize>());
        }
    }

    #[test]
    fn who_keeps_a_tab() {
        // desk-pc kept it and is away; nas takes it over.
        let (was, taken) = (Said { times: 2, by: "pc", what: () }, Said { times: 3, by: "nas", what: () });
        assert_eq!(settle(was, taken).by, "nas", "back again, pc lets go");
        // Two take it over at once, each hearing of the other later.
        let (a, b) = (Said { times: 3, by: "mac", what: () }, Said { times: 3, by: "nas", what: () });
        assert_eq!(settle(a, b), settle(b, a));
        assert_eq!(settle(settle(was, a), b), settle(was, settle(b, a)));
        assert_eq!(settle(a, b).by, "nas");
    }

    #[test]
    fn one_setting_changed_on_two_sides() {
        let font = |times, by, what| Said { times, by, what };
        // Apart: once on the Mac, twice at home. Deleted is a value too.
        let (mac, home) = (font(6, "mac", Some(15)), font(7, "nas", None));
        assert_eq!(settle(mac, home).what, None);
        assert_eq!(settle(font(7, "mac", Some(15)), home), settle(home, font(7, "mac", Some(15))));
    }
}

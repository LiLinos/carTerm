//! The fixed cases of S13, item 2. Services: mac, nas, pc, mini. Devices: phone, pad, old-phone.
use super::*;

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
    assert_eq!(mac.list.founder(), Some("mac"));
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

//! Who may connect (technical-design.md §21.5): devices that were paired with a code shown on
//! the Mac. carTerm keeps the list; the fields are written as it writes them.
use crate::sys;
use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Device {
    pub id: String,
    /// As it calls itself: iPhone, iPad.
    pub name: String,
    /// SHA-256 of its secret, which only the device has.
    hash: String,
    /// Seconds since 2001.
    paired: f64,
    pub seen: f64,
    /// On a server: the Mac that lets it in.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mac: Option<String>,
}

const VALID: Duration = Duration::from_secs(300);
const TRIES: u32 = 5;

#[derive(Default)]
pub struct Devices {
    pub list: Vec<Device>,
    /// What is shown on the Mac, until when, and how many more wrong ones are allowed.
    code: Option<(String, Instant, u32)>,
}

fn now() -> f64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64()) - 978_307_200.0
}
fn hash(secret: &str) -> String {
    sys::base64(&sys::sha256(secret.as_bytes()))
}
/// Takes as long for any two of the same length.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0, |r, (a, b)| r | (a ^ b)) == 0
}

impl Devices {
    /// carTerm's list; what is known here of when they were seen may be newer.
    pub fn take(&mut self, mut list: Vec<Device>) {
        for d in &mut list {
            if let Some(o) = self.list.iter().find(|o| o.id == d.id) {
                d.seen = d.seen.max(o.seen);
            }
        }
        self.list = list;
    }
    /// On a server: those of one Mac, as it knows them. Those that it knew before and does not now
    /// are returned.
    pub fn of(&mut self, mac: &str, mut its: Vec<Device>) -> Vec<String> {
        its.iter_mut().for_each(|d| d.mac = Some(mac.into()));
        let lost = self.list.iter().filter(|d| d.mac.as_deref() == Some(mac) && !its.iter().any(|n| n.id == d.id && n.hash == d.hash)).map(|d| d.id.clone()).collect();
        self.list.retain(|d| d.mac.as_deref() != Some(mac));
        self.list.append(&mut its);
        lost
    }
    pub fn show(&mut self, digits: Option<String>) {
        self.code = digits.map(|d| (d, Instant::now() + VALID, TRIES));
    }
    /// The code that is shown can still be used.
    pub fn is_shown(&self) -> bool {
        self.code.is_some()
    }
    /// The device's secret, for the one time it is said; or why not: `none` (no code is shown,
    /// or it is too old) or `wrong`.
    pub fn pair(&mut self, digits: &str, name: &str) -> Result<(String, Device), &'static str> {
        let Some((code, until, left)) = self.code.take().filter(|c| c.1 > Instant::now()) else { return Err("none") };
        if !same(digits, &code) {
            self.code = (left > 1).then_some((code, until, left - 1));
            return Err("wrong");
        }
        let (secret, at) = (sys::hex(&sys::random::<32>()), now());
        let mut shown: String = name.chars().filter(|c| !c.is_control()).take(40).collect();
        if shown.is_empty() {
            shown = "?".into();
        }
        let d = Device { id: sys::uuid(), name: shown, hash: hash(&secret), paired: at, seen: at, mac: None };
        self.list.push(d.clone());
        Ok((secret, d))
    }
    pub fn with(&self, secret: Option<&str>) -> Option<&Device> {
        let h = hash(secret.filter(|s| !s.is_empty())?);
        self.list.iter().find(|d| same(&d.hash, &h))
    }
    pub fn seen(&mut self, id: &str) {
        if let Some(d) = self.list.iter_mut().find(|d| d.id == id) {
            d.seen = now();
        }
    }
    pub fn remove(&mut self, id: &str) {
        self.list.retain(|d| d.id != id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairing() {
        let mut all = Devices::default();
        assert_eq!(all.pair("000000", "x").err(), Some("none"));
        all.show(Some("123456".into()));
        assert_eq!([all.pair("111111", "x").err(), all.pair("", "x").err()], [Some("wrong"); 2]);
        let (secret, d) = all.pair("123456", "iPhone\n").unwrap();
        assert_eq!((d.name.as_str(), secret.len()), ("iPhone", 64));
        // Once only.
        assert_eq!(all.pair("123456", "x").err(), Some("none"));
        assert_eq!(all.with(Some(&secret)), Some(&d));
        assert!([Some(secret.to_uppercase().as_str()), Some(""), None].iter().all(|s| all.with(*s).is_none()));
        assert!(!serde_json::to_string(&all.list).unwrap().contains(&secret));
        // As carTerm has it; what is known here may be newer.
        let old = Device { seen: 1.0, ..d.clone() };
        all.take(vec![old]);
        assert_eq!(all.list, [d.clone()]);
        all.remove(&d.id);
        assert!(all.with(Some(&secret)).is_none());
        // Too often, too late, taken back.
        all.show(Some("123456".into()));
        (0..TRIES).for_each(|_| _ = all.pair("111111", "x"));
        assert!(!all.is_shown() && all.pair("123456", "x").err() == Some("none"));
        all.show(Some("123456".into()));
        all.code.as_mut().unwrap().1 = Instant::now();
        assert_eq!(all.pair("123456", "x").err(), Some("none"));
        all.show(Some("123456".into()));
        all.show(None);
        assert_eq!(all.pair("123456", "x").err(), Some("none"));
    }

    /// As versions of carTerm before the service have kept it.
    #[test]
    fn the_list_of_before() {
        let s = r#"[{"id":"3F2504E0-4F89-41D3-9A0C-0305E82C3301","name":"iPad","hash":"ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=","paired":804500000.25,"seen":804500001}]"#;
        let mut all = Devices::default();
        all.take(serde_json::from_str(s).unwrap());
        assert_eq!(all.with(Some("abc")).unwrap().name, "iPad");
    }

    #[test]
    fn those_of_several_macs() {
        let d = |id: &str, secret: &str| Device { id: id.into(), name: "x".into(), hash: hash(secret), paired: 0.0, seen: 0.0, mac: None };
        let mut all = Devices::default();
        assert!(all.of("A", vec![d("1", "a"), d("2", "b")]).is_empty() && all.of("B", vec![d("3", "c")]).is_empty());
        // One is gone, one has another key.
        assert_eq!(all.of("A", vec![d("2", "new"), d("4", "e")]), ["1", "2"]);
        assert_eq!(["a", "b", "new", "e", "c"].map(|s| all.with(Some(s)).is_some()), [false, false, true, true, true]);
        assert_eq!(all.of("A", vec![]).len(), 2);
        assert_eq!(all.list.len(), 1);
    }
}

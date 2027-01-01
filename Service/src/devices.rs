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
    /// The same of a secret that it has made itself, for the user's Mac when that has not
    /// paired it (§23.11): this service never knows it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    own: Option<String>,
}

const VALID: Duration = Duration::from_secs(300);
const TRIES: u32 = 5;

#[derive(Default)]
pub struct Devices {
    pub list: Vec<Device>,
    /// Members of the network that have shown who they are (`link.rs`): good until this
    /// service ends, when they show it again.
    passes: Vec<Device>,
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
pub fn same(a: &str, b: &str) -> bool {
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
    /// As the user's Mac is to know them.
    pub fn for_mac(&self) -> Vec<Device> {
        self.list.iter().map(|d| Device { hash: d.own.clone().unwrap_or_default(), own: None, ..d.clone() }).collect()
    }
    pub fn show(&mut self, digits: Option<String>) {
        self.code = digits.map(|d| (d, Instant::now() + VALID, TRIES));
    }
    /// The code that is shown can still be used.
    pub fn is_shown(&self) -> bool {
        self.code.is_some()
    }
    /// The digits that are shown, for the one thing that they are good for: a device, or this
    /// service coming into another one's network (§23.14). Err: `none` (no code is shown, or it
    /// is too old) or `wrong`, a few times.
    pub fn redeem(&mut self, digits: &str) -> Result<(), &'static str> {
        let Some((code, until, left)) = self.code.take().filter(|c| c.1 > Instant::now()) else { return Err("none") };
        if !same(digits, &code) {
            self.code = (left > 1).then_some((code, until, left - 1));
            return Err("wrong");
        }
        Ok(())
    }
    /// The device's secret, for the one time it is said; or why not, as `redeem` says.
    /// `id`: one that has an id of its own, a Mac: paired once more it is still one.
    pub fn pair(&mut self, digits: &str, name: &str, own: Option<&str>, id: Option<&str>) -> Result<(String, Device), &'static str> {
        self.redeem(digits)?;
        let (secret, at) = (sys::hex(&sys::random::<32>()), now());
        let mut shown: String = name.chars().filter(|c| !c.is_control()).take(40).collect();
        if shown.is_empty() {
            shown = "?".into();
        }
        let id = id.filter(|i| i.len() == 36 && i.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')).map_or_else(sys::uuid, String::from);
        self.remove(&id);
        let d = Device { id, name: shown, hash: hash(&secret), paired: at, seen: at, own: own.filter(|o| o.len() == 44).map(String::from) };
        self.list.push(d.clone());
        Ok((secret, d))
    }
    pub fn with(&self, secret: Option<&str>) -> Option<&Device> {
        let h = hash(secret.filter(|s| !s.is_empty())?);
        self.list.iter().chain(&self.passes).find(|d| same(&d.hash, &h))
    }
    /// A pass for a member, for the one time it is said. Each of its pages has one.
    pub fn let_in(&mut self, id: &str, name: &str) -> String {
        const EACH: usize = 8;
        let (secret, at) = (sys::hex(&sys::random::<32>()), now());
        if self.passes.iter().filter(|d| d.id == id).count() >= EACH {
            let first = self.passes.iter().position(|d| d.id == id).expect("counted");
            self.passes.remove(first);
        }
        self.passes.push(Device { id: id.into(), name: name.into(), hash: hash(&secret), paired: at, seen: at, own: None });
        secret
    }
    pub fn knows(&self, id: &str) -> bool {
        self.list.iter().chain(&self.passes).any(|d| d.id == id)
    }
    pub fn seen(&mut self, id: &str) {
        if let Some(d) = self.list.iter_mut().find(|d| d.id == id) {
            d.seen = now();
        }
    }
    pub fn remove(&mut self, id: &str) {
        self.list.retain(|d| d.id != id);
        self.passes.retain(|d| d.id != id);
    }
    /// No pass counts any more; whose they were, if they are not of the list as well.
    pub fn forget_passes(&mut self) -> Vec<String> {
        let had: Vec<String> = self.passes.drain(..).map(|d| d.id).collect();
        had.into_iter().filter(|i| !self.list.iter().any(|d| d.id == *i)).collect()
    }
    /// Those with a pass or of the list, by their ids.
    pub fn ids(&self) -> Vec<String> {
        self.list.iter().chain(&self.passes).map(|d| d.id.clone()).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairing() {
        let mut all = Devices::default();
        assert_eq!(all.pair("000000", "x", None, None).err(), Some("none"));
        all.show(Some("123456".into()));
        assert_eq!([all.pair("111111", "x", None, None).err(), all.pair("", "x", None, None).err()], [Some("wrong"); 2]);
        let (secret, d) = all.pair("123456", "iPhone\n", None, None).unwrap();
        assert_eq!((d.name.as_str(), secret.len()), ("iPhone", 64));
        // Once only.
        assert_eq!(all.pair("123456", "x", None, None).err(), Some("none"));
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
        (0..TRIES).for_each(|_| _ = all.pair("111111", "x", None, None));
        assert!(!all.is_shown() && all.pair("123456", "x", None, None).err() == Some("none"));
        all.show(Some("123456".into()));
        all.code.as_mut().unwrap().1 = Instant::now();
        assert_eq!(all.pair("123456", "x", None, None).err(), Some("none"));
        all.show(Some("123456".into()));
        all.show(None);
        assert_eq!(all.pair("123456", "x", None, None).err(), Some("none"));
        // A Mac that comes again: one, with the new secret only.
        let id = "3F2504E0-4F89-41D3-9A0C-0305E82C3301";
        let [a, b] = ["old", "new"].map(|n| { all.show(Some("123456".into())); all.pair("123456", n, None, Some(id)).unwrap() });
        assert_eq!((all.list.len(), all.with(Some(&a.0)), all.with(Some(&b.0)).unwrap().id.as_str()), (1, None, id));
        all.show(Some("123456".into()));
        assert_eq!(all.pair("123456", "x", None, Some("../x")).unwrap().1.id.len(), 36);
    }

    /// As versions of carTerm before the service have kept it.
    #[test]
    fn the_list_of_before() {
        let s = r#"[{"id":"3F2504E0-4F89-41D3-9A0C-0305E82C3301","name":"iPad","hash":"ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=","paired":804500000.25,"seen":804500001}]"#;
        let mut all = Devices::default();
        all.take(serde_json::from_str(s).unwrap());
        assert_eq!(all.with(Some("abc")).unwrap().name, "iPad");
    }

    /// Paired with a server, the Mac knows it by the secret of its own, and only by that.
    #[test]
    fn two_secrets() {
        let mut all = Devices::default();
        all.show(Some("123456".into()));
        let (secret, _) = all.pair("123456", "iPhone", Some(&hash("its own")), None).unwrap();
        let mut mac = Devices::default();
        mac.take(all.for_mac());
        assert_eq!([all.with(Some(&secret)).is_some(), all.with(Some("its own")).is_some()], [true, false]);
        assert_eq!([mac.with(Some(&secret)).is_some(), mac.with(Some("its own")).is_some()], [false, true]);
        // One without: nobody can be it.
        all.show(Some("123456".into()));
        all.pair("123456", "old", None, None).unwrap();
        mac.take(all.for_mac());
        assert_eq!((mac.list.len(), mac.with(Some("")).is_none()), (2, true));
    }
}

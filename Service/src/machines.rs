//! The machines of the user's network, alike on every service of it (technical-design.md §23.14,
//! step 3). Each service has the items that any of them made, with how often each was changed and
//! by whom last, and takes of two the one that was changed more often: so all come to have the
//! same items, whatever came first. The list is worked out of the items, in the same way
//! everywhere. A service's own list stays where it is (hosts.json, or carTerm's on a Mac): what
//! was changed there since both were last alike counts as one more change of that item, and what
//! was changed elsewhere is to be written there.
use crate::link::{Standing, link};
use crate::own;
use crate::sys;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Mutex;

/// What is not for the others of a machine: how it looks on a screen beyond its colour mark
/// (the colour scheme, the font) is of each device (§23.14), and so is what only one machine can
/// use: the files of keys, a proxy, ports that are forwarded, the page of its service as a Mac
/// reaches it. All else is the same on every service, also what a newer one has begun to say:
/// `keeper` and `serviceId` are the ids of the service that keeps the tabs there, and of the one
/// that runs on it.
pub const LOCAL: [&str; 7] = ["identityFile", "proxy", "theme", "font", "profile", "forwards", "service"];
/// Whose ssh config has it: only there its address is changed.
pub const OWNER: &str = "from";
fn is_shared(key: &str) -> bool {
    !LOCAL.contains(&key)
}
/// Where it is. Two of one name with the same are one machine.
const ADDRESS: [&str; 3] = ["hostName", "user", "port"];
/// What another service does not change of a machine of this one's own ssh config.
pub const FIXED: [&str; 5] = ["hostName", "user", "port", "proxyJump", OWNER];
/// So many answers to carTerm are remembered, until it says which one its list is like.
const PENDING: usize = 4;

type Entry = Map<String, Value>;

/// A machine as the network has it. `born` (its key): which it is, from when it was made; it
/// begins with the id of the service that made it.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Item {
    pub name: String,
    /// What the service that made it was called then.
    #[serde(default)]
    pub at: String,
    /// How often it was changed, and by which service last.
    pub n: u64,
    pub by: String,
    /// None: deleted.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub v: Option<Entry>,
    /// Of a deleted one: which entry it was then (`own::mark`).
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub was: String,
}
pub type Items = BTreeMap<String, Item>;

/// A machine of this service's own list: which item it is, and what that said when both were
/// last alike.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Had {
    born: String,
    v: Entry,
}
type Base = BTreeMap<String, Had>;

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Kept {
    items: Items,
    /// By their names here.
    base: Base,
    /// This service has said its list before.
    begun: bool,
    /// On a Mac: what carTerm was told, until it says that its list is so.
    pending: Vec<(String, Base)>,
}

/// A service's own list, as the others are to have it.
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Said {
    pub list: BTreeMap<String, Entry>,
    /// Those of its own ssh config: their names and addresses stay as they are.
    pub fixed: BTreeSet<String>,
    /// Those of which it cannot say just now what they are: as they were.
    pub hold: BTreeSet<String>,
    /// The list is gone as a whole: nobody has deleted the machines one by one.
    pub lost: bool,
}

/// What its list is to be.
#[derive(Debug, Default, PartialEq)]
pub struct Told {
    pub list: BTreeMap<String, Entry>,
    /// Called otherwise from now on, before anything else.
    pub renamed: Vec<(String, String)>,
    /// Which item each one is.
    pub borns: BTreeMap<String, String>,
    /// Which answer this is.
    pub mark: String,
    /// The items are others than before: the network is to hear of it.
    pub news: bool,
}

/// How a list is said.
pub struct How<'a> {
    /// carTerm's list is as the answer with that mark said.
    pub seen: Option<&'a str>,
    /// The list is made as the answer says at once.
    pub direct: bool,
    /// What is new here gives way to what the others have: a service that comes to them.
    pub yields: bool,
    /// Whether the list here can have that one.
    pub can: &'a dyn Fn(&str, &Entry) -> bool,
}

fn newer(a: &Item, b: &Item) -> bool {
    (a.n, &a.by) > (b.n, &b.by)
}
fn mark_of(items: &Items) -> String {
    own::mark(&serde_json::to_string(items).unwrap_or_default())
}
fn mark_of_entry(v: &Entry) -> String {
    own::mark(&serde_json::to_string(v).unwrap_or_default())
}

/// Takes of theirs what was changed more often. true: something was.
pub fn merge(mine: &mut Items, theirs: Items) -> bool {
    let mut news = false;
    for (born, item) in theirs {
        let is_sound = own::is_name(&item.name) && born.len() < 128 && item.by.len() < 64 && item.at.len() < 64 && item.was.len() < 64;
        if is_sound && mine.get(&born).is_none_or(|m| newer(&item, m)) {
            mine.insert(born, item);
            news = true;
        }
    }
    news
}

fn address(v: &Entry) -> [Option<&Value>; 3] {
    ADDRESS.map(|k| v.get(k))
}

/// The list: which item has which name. And of those that are the same machine as another of
/// the list, which one stands for each.
fn view(items: &Items) -> (BTreeMap<String, String>, BTreeMap<String, String>) {
    let mut groups: BTreeMap<&str, Vec<(&String, &Item, &Entry)>> = BTreeMap::new();
    for (born, i) in items {
        if let Some(v) = &i.v {
            groups.entry(&i.name).or_default().push((born, i, v));
        }
    }
    // The one that was changed most often has the name.
    for g in groups.values_mut() {
        g.sort_by(|a, b| (b.1.n, &b.1.by, b.0).cmp(&(a.1.n, &a.1.by, a.0)));
    }
    let (mut shown, mut stands) = (BTreeMap::new(), BTreeMap::new());
    for (name, g) in &groups {
        shown.insert(name.to_string(), g[0].0.clone());
    }
    for (name, g) in &groups {
        for (i, (born, item, v)) in g.iter().enumerate().skip(1) {
            if let Some(same) = g[..i].iter().find(|o| address(o.2) == address(v)) {
                let its = stands.get(same.0).unwrap_or(same.0).clone();
                stands.insert(born.to_string(), its);
                continue;
            }
            // Another machine of that name: both stay, this one with where it was made.
            let with = format!("{name}@{}", if item.at.is_empty() { "other" } else { &item.at });
            for k in 1.. {
                let as_name = if k == 1 { with.clone() } else { format!("{with}-{k}") };
                match shown.get(&as_name) {
                    None => _ = shown.insert(as_name, born.to_string()),
                    Some(other) if items[other].v.as_ref().is_some_and(|o| address(o) == address(v)) => _ = stands.insert(born.to_string(), other.clone()),
                    Some(_) => continue,
                }
                break;
            }
        }
    }
    (shown, stands)
}

/// As a part of a machine's name.
fn plain(name: &str) -> String {
    let s = name.split(|c: char| !c.is_ascii_alphanumeric()).filter(|p| !p.is_empty()).collect::<Vec<_>>().join("-");
    if s.is_empty() { "other".into() } else { s }
}

impl Kept {
    fn change(&mut self, born: &str, me: &str, v: Option<Entry>) {
        if let Some(i) = self.items.get_mut(born) {
            if v.is_none() {
                i.was = i.v.as_ref().map(mark_of_entry).unwrap_or_default();
            }
            (i.n, i.by, i.v) = (i.n + 1, me.into(), v);
        }
    }

    /// What this service's own list says now, and what it is to be.
    fn tell(&mut self, me: &str, at: &str, said: &Said, how: &How) -> Told {
        if how.direct {
            self.pending.clear();
        } else if let Some(i) = self.pending.iter().position(|p| how.seen == Some(p.0.as_str())) {
            self.base = self.pending.remove(i).1;
            self.pending.clear();
        }
        let before = mark_of(&self.items);
        // What was changed here since.
        if !said.lost {
            let gone: Vec<_> = self.base.keys().filter(|n| !said.list.contains_key(*n) && !said.hold.contains(*n)).cloned().collect();
            for name in gone {
                let had = self.base.remove(&name).expect("there");
                self.change(&had.born, me, None);
            }
        }
        let (shown, _) = view(&self.items);
        for (name, v) in said.list.iter().filter(|(n, _)| !said.hold.contains(*n) && own::is_name(n)) {
            let born = match self.base.get(name) {
                Some(had) if had.v == *v => continue,
                Some(had) => {
                    let born = had.born.clone();
                    self.change(&born, me, Some(v.clone()));
                    born
                }
                // New here. One of that name and address that the network has already is it.
                None => {
                    let known = shown.get(name).filter(|b| !self.base.values().any(|h| h.born == **b)).map(|b| (b.clone(), &self.items[b])).filter(|(_, i)| i.v.as_ref().is_some_and(|its| address(its) == address(v)));
                    match known.map(|(b, i)| (b, i.v.as_ref() != Some(v) && i.n == 0)) {
                        // What a server had before it knew of the others does not count against
                        // what somebody says now.
                        Some((b, true)) if !how.yields => {
                            self.change(&b, me, Some(v.clone()));
                            b
                        }
                        Some((b, _)) => b,
                        // One of its own ssh config that another service has deleted stays
                        // away from the others for as long as it is what it was then.
                        None if said.fixed.contains(name) && self.items.iter().any(|(b, i)| b.starts_with(me) && i.name == *name && i.v.is_none() && i.by != me && i.was == mark_of_entry(v)) => continue,
                        None => {
                            let b = format!("{me}.{}", sys::hex(&sys::random::<8>()));
                            self.items.insert(b.clone(), Item { name: name.clone(), at: plain(at), n: if how.yields { 0 } else { 1 }, by: me.into(), v: Some(v.clone()), was: String::new() });
                            b
                        }
                    }
                }
            };
            self.base.insert(name.clone(), Had { born, v: v.clone() });
        }
        // One of this list that is the same machine as another one of the network: that one
        // from now on, and its double is gone.
        let (_, stands) = view(&self.items);
        let doubles: Vec<_> = self.base.iter().filter_map(|(n, h)| Some((n.clone(), h.born.clone(), stands.get(&h.born)?.clone()))).collect();
        for (name, was, now) in doubles {
            self.change(&was, me, None);
            self.base.get_mut(&name).expect("there").born = now;
        }
        let (shown, _) = view(&self.items);
        let here: BTreeMap<&String, &String> = self.base.iter().map(|(n, h)| (&h.born, n)).collect();
        let (mut t, mut next, mut others) = (Told::default(), Base::new(), vec![]);
        let mut put = |t: &mut Told, local: String, born: &String| {
            let v = self.items[born].v.clone().expect("shown");
            if (how.can)(&local, &v) && !next.contains_key(&local) {
                t.list.insert(local.clone(), v.clone());
                t.borns.insert(local.clone(), born.clone());
                next.insert(local, Had { born: born.clone(), v });
            }
        };
        for (name, born) in &shown {
            match here.get(born) {
                // The names of this service's own ssh config are as they are here, whatever
                // the network calls what.
                Some(l) if said.fixed.contains(*l) || said.fixed.contains(name) => put(&mut t, (*l).clone(), born),
                Some(l) => {
                    if *l != name {
                        t.renamed.push(((*l).clone(), name.clone()));
                    }
                    put(&mut t, name.clone(), born);
                }
                None if said.fixed.contains(name) => others.push((name, born)),
                None => put(&mut t, name.clone(), born),
            }
        }
        // Another machine than the one that is called so here: with where it was made.
        for (name, born) in others {
            let at = Some(&self.items[born].at).filter(|a| !a.is_empty()).map_or("other", String::as_str);
            let free = (1..).map(|k| if k == 1 { format!("{name}@{at}") } else { format!("{name}@{at}-{k}") }).find(|n| !shown.contains_key(n) && !self.base.contains_key(n) && !said.list.contains_key(n) && !t.list.contains_key(n)).expect("endless");
            put(&mut t, free, born);
        }
        drop(put);
        for h in &said.hold {
            if let Some(b) = self.base.get(h).filter(|_| !next.contains_key(h)) {
                next.insert(h.clone(), b.clone());
            }
        }
        t.mark = own::mark(&serde_json::to_string(&t.list).unwrap_or_default());
        t.news = mark_of(&self.items) != before;
        self.begun = true;
        if how.direct {
            self.base = next;
        } else {
            self.pending.retain(|p| p.0 != t.mark);
            self.pending.push((t.mark.clone(), next));
            if self.pending.len() > PENDING {
                self.pending.remove(0);
            }
        }
        t
    }

    /// A machine of this service's own list is called otherwise, by whoever uses it here.
    fn renamed(&mut self, me: &str, was: &str, name: &str) {
        if let Some(had) = self.base.remove(was).filter(|_| !self.base.contains_key(name) && own::is_name(name)) {
            if let Some(i) = self.items.get_mut(&had.born) {
                (i.name, i.n, i.by) = (name.into(), i.n + 1, me.into());
            }
            self.base.insert(name.into(), had);
        }
        for (_, base) in &mut self.pending {
            if let Some(had) = base.remove(was).filter(|_| !base.contains_key(name)) {
                base.insert(name.into(), had);
            }
        }
    }

    /// This service comes into the network of others: where two have one name, the one that was
    /// there keeps it.
    fn joined(&mut self) {
        self.items.values_mut().for_each(|i| i.n = 0);
    }
}

// This service's own.

static KEPT: Mutex<Option<Kept>> = Mutex::new(None);

/// With what this service has of the network's machines. None: it is in no network.
fn with<R>(changes: bool, f: impl FnOnce(&mut Kept, &str, &str) -> R) -> Option<R> {
    if link().standing() != Standing::Member {
        return None;
    }
    let (me, name) = link().who()?;
    let file = link().beside("machines")?;
    let mut k = KEPT.lock().unwrap();
    let kept = k.get_or_insert_with(|| std::fs::read(&file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default());
    if !changes {
        return Some(f(kept, &me, &name));
    }
    let before = serde_json::to_string(kept).unwrap_or_default();
    let r = f(kept, &me, &name);
    let now = serde_json::to_string(kept).unwrap_or_default();
    if now != before && let Err(e) = own::write(&file, &now) {
        crate::log(&format!("machines: {e}"), true);
    }
    Some(r)
}

/// For the others of the network, with whose they are. None: this service is in none.
pub fn state() -> Option<Value> {
    with(false, |k, me, _| json!({ "items": k.items, "id": me }))
}
/// Which items these are, in a few letters: for whoever only wants to know when they are others.
pub fn mark() -> String {
    with(false, |k, _, _| mark_of(&k.items)).unwrap_or_default()
}
/// What another service of the network has. true: something of it is new here. Those of a
/// service that is no member here are of another network, and not taken.
pub fn take(theirs: &Value) -> bool {
    let from = theirs["id"].as_str().unwrap_or("");
    if !link().members().iter().any(|m| m.service && m.id.eq_ignore_ascii_case(from)) {
        return false;
    }
    let Ok(items) = serde_json::from_value::<Items>(theirs["items"].clone()) else { return false };
    with(true, |k, _, _| merge(&mut k.items, items)).unwrap_or(false)
}
/// A machine of this service's own list is called otherwise, by whoever uses it here.
pub fn renamed(was: &str, name: &str) {
    with(true, |k, me, _| k.renamed(me, was, name));
}
/// This service has taken the list of members of another: its machines give way to theirs.
pub fn joined() {
    with(true, |k, _, _| k.joined());
    heard();
}
/// It is in no network any more: what it had of the others' is of no use here.
pub fn left() {
    *KEPT.lock().unwrap() = None;
    if let Some(f) = link().beside("machines") {
        let _ = std::fs::remove_file(f);
    }
}
/// Something of the others' is new here: this service's own list follows. carTerm's does when
/// it hears that the items are others (`mesh::told`).
pub fn heard() {
    let web = crate::web::web();
    if web.is_a_server() {
        web.look_again();
    } else {
        look();
    }
    crate::mesh::changed();
}

/// What carTerm asks on a Mac, and what it carries between two services that have no line
/// (`Ask::Machines`).
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Asked {
    /// Its list; None: it only carries.
    said: Option<Said>,
    seen: Option<String>,
    renamed: Vec<(String, String)>,
    /// The items of another service.
    theirs: Option<Value>,
}
pub fn asked(a: Asked) -> Value {
    let news = a.theirs.as_ref().is_some_and(take);
    a.renamed.iter().for_each(|(was, name)| renamed(was, name));
    let told = a.said.as_ref().and_then(|s| with(true, |k, me, name| k.tell(me, name, s, &How { seen: a.seen.as_deref(), direct: false, yields: false, can: &|_, _| true })));
    // Whoever carries looks at the files here as well: they may have been changed by hand.
    if a.theirs.is_some() {
        heard();
    } else if news || told.as_ref().is_some_and(|t| t.news) {
        crate::mesh::changed();
    }
    // What the machines are called here, by which item each is: for a Mac that asks for one.
    let names: Map<String, Value> = with(false, |k, _, _| k.base.iter().map(|(n, h)| (h.born.clone(), n.clone().into())).collect()).unwrap_or_default();
    // `at`: which items these are now, as the line that carTerm watches says it (`mesh::told`).
    let mut v = json!({ "t": "machines", "state": state(), "names": names, "at": mark() });
    if let Some(t) = told {
        (v["list"], v["renamed"], v["borns"], v["mark"]) = (json!(t.list), json!(t.renamed), json!(t.borns), t.mark.into());
    }
    v
}

/// Nothing where ssh has its own, and nothing that says nothing.
fn tidy(mut e: Entry) -> Entry {
    if e.get("port").is_some_and(|p| p == 22) {
        e.remove("port");
    }
    e.retain(|k, v| !(v.is_null() || v == "" && k != "remoteLang" || v == false || v.as_array().is_some_and(Vec::is_empty)));
    e
}

/// The machines on the way as addresses: a name may be another machine elsewhere. Of the first
/// its own way counts too, as ssh has it.
fn way(jump: &str, hosts: &Entry, aliases: &Entry, user: &str, depth: usize) -> String {
    let mut out = vec![];
    for (i, h) in jump.split(',').map(str::trim).filter(|h| !h.is_empty()).enumerate() {
        let its = hosts.get(h).and_then(Value::as_object).filter(|e| e.contains_key("hostName")).or_else(|| aliases.get(h).and_then(Value::as_object));
        let Some(e) = its.filter(|_| depth < 8) else {
            let (who, at) = h.rsplit_once('@').unwrap_or((user, h));
            // As ssh reads one on the way: an IPv6 address in brackets.
            let at = if at.matches(':').count() > 1 && !at.starts_with('[') { format!("[{at}]") } else { at.to_string() };
            out.push(if who.is_empty() { at } else { format!("{who}@{at}") });
            continue;
        };
        if let Some(j) = e.get("proxyJump").and_then(Value::as_str).filter(|_| i == 0) {
            out.push(way(j, hosts, aliases, user, depth + 1));
        }
        let (host, port) = (e["hostName"].as_str().unwrap_or(h), e.get("port").and_then(Value::as_u64).and_then(|p| u16::try_from(p).ok()));
        let who = e.get("user").and_then(Value::as_str).unwrap_or(user);
        // As ssh reads one on the way: an IPv6 address in brackets.
        let host = if host.contains(':') && !host.starts_with('[') { format!("[{host}]") } else { host.to_string() };
        let at = port.filter(|p| *p != 22).map_or(host.clone(), |p| format!("{host}:{p}"));
        out.push(format!("{}{at}", if who.is_empty() { String::new() } else { format!("{who}@") }));
    }
    out.join(",")
}

/// What this server's own files say, as the others are to have it: its hosts.json, and the
/// machines of the user's own ssh config here where others get there too. `aliases`: where
/// those lead. `user`: who logs in from here where nobody is named.
pub fn said_of(hosts: &Entry, aliases: &Entry, own_name: &str, user: &str) -> Said {
    let mut s = Said::default();
    let names: BTreeSet<&String> = hosts.keys().chain(aliases.keys()).collect();
    for name in names {
        match entry_of(name, hosts, aliases, own_name, user) {
            Some((e, is_alias)) => {
                if is_alias {
                    s.fixed.insert(name.clone());
                }
                s.list.insert(name.clone(), e);
            }
            // What this server says nothing of keeps its name here, and whatever the others have
            // under that name stays theirs. Its own name is free: for what the others know it as.
            None if name != own_name => {
                s.fixed.insert(name.clone());
                s.hold.insert(name.clone());
            }
            None => {}
        }
    }
    s
}
/// One of them as the others are to have it, and whether its address stands in the ssh config
/// here. None: nothing that they could use.
fn entry_of(name: &str, hosts: &Entry, aliases: &Entry, own_name: &str, user: &str) -> Option<(Entry, bool)> {
    if !own::is_name(name) || name.starts_with("docker:") {
        return None;
    }
    // This machine itself is one of them when somebody has said where it is.
    let alias = aliases.get(name).and_then(Value::as_object).filter(|_| name != own_name);
    // Something that is no machine: not ours to touch.
    let said = match hosts.get(name) {
        Some(v) => v.as_object()?.clone(),
        None => Map::new(),
    };
    // Only a Mac gets there: through a proxy of its own, or by the page of its service.
    if said.contains_key("proxy") || said.contains_key("service") {
        return None;
    }
    let mut e: Entry = said.iter().filter(|(k, _)| is_shared(k)).map(|(k, v)| (k.clone(), v.clone())).collect();
    let is_alias = !e.contains_key("hostName");
    if is_alias {
        // Where it is stands in the ssh config here; without that, it is only a colour.
        let a = alias?;
        for k in FIXED {
            e.remove(k);
        }
        e.extend(a.iter().filter(|(k, _)| FIXED.contains(&k.as_str())).map(|(k, v)| (k.clone(), v.clone())));
        e.insert(OWNER.into(), own_name.into());
    }
    // This machine itself, a virtual machine on it perhaps: nobody else gets there. Behind
    // another machine it is that one's.
    let host = e.get("hostName").and_then(Value::as_str).unwrap_or("");
    if host.is_empty() || !e.contains_key("proxyJump") && (host == "localhost" || host == "::1" || host.starts_with("127.")) {
        return None;
    }
    if !e.contains_key("user") && !user.is_empty() {
        e.insert("user".into(), user.into());
    }
    if let Some(j) = e.get("proxyJump").and_then(Value::as_str).map(|j| way(j, hosts, aliases, user, 0)) {
        e.insert("proxyJump".into(), j.into());
    }
    Some((tidy(e), is_alias))
}

/// hosts.json as it is to be, when the list is to be as `told` has it. `said`: what it says
/// now. None: it is so already.
pub fn written(hosts: &Entry, said: &Said, told: &Told, own_name: &str) -> Option<Entry> {
    let mut all = hosts.clone();
    // All at once: one may take the name that another had.
    let moved: Vec<_> = told.renamed.iter().filter_map(|(was, now)| Some((now, all.remove(was)?))).collect();
    for (now, v) in moved {
        all.entry(now.clone()).or_insert(v);
    }
    // What the list said of that one until now: under the name that it had.
    let was = |name: &str| match told.renamed.iter().find(|(_, n)| n == name) {
        Some((w, _)) => said.list.get(w),
        None => said.list.get(name).filter(|_| !told.renamed.iter().any(|(w, _)| w == name)),
    };
    for (name, v) in &told.list {
        let before = was(name);
        if before == Some(v) {
            continue;
        }
        let is_fixed = said.fixed.contains(name);
        let mut o = all.get(name).and_then(Value::as_object).cloned().unwrap_or_default();
        let keys: BTreeSet<&String> = v.keys().chain(before.into_iter().flat_map(Map::keys)).collect();
        for k in keys.into_iter().filter(|k| is_shared(k) && !(is_fixed && FIXED.contains(&k.as_str()))) {
            match v.get(k) {
                Some(x) if before.and_then(|b| b.get(k)) != Some(x) => _ = o.insert(k.clone(), x.clone()),
                None => _ = o.remove(k),
                _ => {}
            }
        }
        if o.is_empty() { all.remove(name); } else { all.insert(name.clone(), o.into()); }
    }
    // Deleted elsewhere. One of the ssh config here is there for as long as that has it.
    for name in said.list.keys().filter(|n| !told.list.contains_key(*n) && !said.fixed.contains(*n) && !said.hold.contains(*n) && !told.renamed.iter().any(|(w, _)| w == *n)) {
        match all.get_mut(name).and_then(Value::as_object_mut).filter(|_| name == own_name) {
            // This machine itself: how it looks stays, and what only it has.
            Some(o) => o.retain(|k, _| k == "color" || !is_shared(k)),
            None => _ = all.remove(name),
        }
    }
    (all != *hosts).then_some(all)
}

/// `new` was worked out of `had`; what somebody has changed in the file since then stays as they
/// have it, and counts as their change the next time.
fn since(now: &Entry, had: &Entry, mut new: Entry) -> Entry {
    for name in now.keys().chain(had.keys()).filter(|n| now.get(*n) != had.get(*n)) {
        match now.get(name) {
            Some(v) => _ = new.insert(name.clone(), v.clone()),
            None => _ = new.remove(name),
        }
    }
    new
}

/// Where the files say what this service's list is: its own list and the network's, each as the
/// other has it now. On a Mac with carTerm that asks (`asked`). true: the items are others
/// than before.
pub fn look() -> bool {
    static ONE: Mutex<()> = Mutex::new(());
    if link().is_carterms() || link().standing() != Standing::Member {
        return false;
    }
    let _one = ONE.lock().unwrap();
    let mine = link().who().map(|w| w.0).unwrap_or_default();
    let others = link().members().iter().filter(|m| m.service).count() > 1;
    let (mut news, mut wrote) = (false, false);
    // Again when what was written is another list than was said.
    for _ in 0..3 {
        let o = own::load();
        // One that cannot be read is left alone until it is right again.
        let Ok(hosts) = own::hosts() else { break };
        let (aliases, unknown) = own::far(&o);
        let mut said = said_of(hosts.as_ref().unwrap_or(&Map::new()), &aliases, &o.name, &std::env::var("USER").unwrap_or_default());
        // Those of the ssh config here that it does not resolve just now: as they were.
        said.fixed.extend(unknown.iter().cloned());
        said.hold.extend(unknown);
        said.lost = hosts.is_none();
        let hosts = hosts.unwrap_or_default();
        let can = |name: &str, v: &Entry| own::machine(name, &Value::Object(v.clone())).is_ok();
        // Made here, by the name that this machine goes by in its own files.
        let Some(told) = with(true, |k, me, _| { let yields = others && !k.begun; k.tell(me, &o.name, &said, &How { seen: None, direct: true, yields, can: &can }) }) else { break };
        news |= told.news;
        let mut new = written(&hosts, &said, &told, &o.name);
        // The one that runs on this machine goes by the name that its machine has.
        let me = told.list.iter().find(|(n, v)| v.get("serviceId").and_then(Value::as_str) == Some(mine.as_str()) && **n != o.name && !said.fixed.contains(*n)).map(|(n, _)| n.clone());
        if let Some(name) = &me {
            let mut all = new.take().unwrap_or_else(|| hosts.clone());
            // How it looks goes along, where nobody has said so of the machine.
            let had = all.remove(&o.name).and_then(|v| v.as_object().cloned()).unwrap_or_default();
            if let Some(e) = all.get_mut(name).and_then(Value::as_object_mut) {
                had.into_iter().for_each(|(k, v)| _ = e.entry(k).or_insert(v));
            }
            new = Some(all);
        }
        let Some(new) = new else { break };
        for (was, now) in &told.renamed {
            crate::web::web().away.renamed(was, now);
        }
        let done = own::edit("hosts.json", |all| { *all = since(all, &hosts, new); Ok(()) }).and_then(|()| match &me {
            Some(name) => own::edit("settings.json", |s| { s.insert("name".into(), name.clone().into()); Ok(()) }),
            None => Ok(()),
        });
        if let Err(e) = done {
            crate::log(&format!("machines: {}", e[1]), true);
            break;
        }
        wrote = true;
    }
    // Its ssh goes by the list as it is now.
    if wrote && let Err(e) = own::ssh_folder(&own::load()) {
        crate::log(&format!("ssh: {e}"), true);
    }
    news
}

#[cfg(test)]
mod tests {
    use super::*;

    fn e(host: &str) -> Entry {
        json!({ "hostName": host, "user": "lin" }).as_object().unwrap().clone()
    }
    fn said(list: &[(&str, Entry)]) -> Said {
        Said { list: list.iter().map(|(n, v)| (n.to_string(), v.clone())).collect(), ..Default::default() }
    }
    const ANY: &dyn Fn(&str, &Entry) -> bool = &|_, _| true;
    fn direct(yields: bool) -> How<'static> {
        How { seen: None, direct: true, yields, can: ANY }
    }
    fn asks(seen: Option<&str>) -> How<'_> {
        How { seen, direct: false, yields: false, can: ANY }
    }
    #[test]
    fn what_is_changed_while_it_is_worked_out_stays() {
        let of = |v: Value| v.as_object().unwrap().clone();
        let had = of(json!({ "gone": { "hostName": "a" }, "other": { "hostName": "b" }, "same": { "hostName": "c" } }));
        // Elsewhere one became green and one came; here one was deleted, one changed, one added.
        let new = of(json!({ "gone": { "hostName": "a" }, "other": { "hostName": "b" }, "same": { "hostName": "c", "color": "green" }, "came": { "hostName": "d" } }));
        let now = of(json!({ "other": { "hostName": "b2" }, "same": { "hostName": "c" }, "mine": { "hostName": "e" } }));
        assert_eq!(since(&now, &had, new.clone()), of(json!({ "other": { "hostName": "b2" }, "same": { "hostName": "c", "color": "green" }, "came": { "hostName": "d" }, "mine": { "hostName": "e" } })));
        assert_eq!(since(&had, &had, new.clone()), new);
    }
    /// One service: its own list, and what it has of the network.
    struct One {
        id: &'static str,
        kept: Kept,
        list: BTreeMap<String, Entry>,
        fixed: BTreeSet<String>,
        yields: bool,
    }
    impl One {
        fn new(id: &'static str, list: &[(&str, Entry)]) -> One {
            let mut o = One { id, kept: Kept::default(), list: said(list).list, fixed: BTreeSet::new(), yields: false };
            o.look();
            o
        }
        /// As a server does: says its list, and makes it as it is told.
        fn look(&mut self) -> Told {
            let s = Said { list: self.list.clone(), fixed: self.fixed.clone(), ..Default::default() };
            let t = self.kept.tell(self.id, self.id, &s, &direct(self.yields));
            self.list = t.list.clone();
            t
        }
        fn meets(&mut self, other: &mut One) {
            for _ in 0..3 {
                merge(&mut self.kept.items, other.kept.items.clone());
                merge(&mut other.kept.items, self.kept.items.clone());
                self.look();
                other.look();
            }
        }
        fn names(&self) -> Vec<&str> {
            self.list.keys().map(String::as_str).collect()
        }
    }

    #[test]
    fn whatever_comes_first() {
        let item = |name: &str, n, by: &str, host: Option<&str>| Item { name: name.into(), at: by.into(), n, by: by.into(), v: host.map(e), was: String::new() };
        let all = [
            ("a.1", item("nas", 1, "a", Some("10.0.0.1"))), ("a.1", item("nas", 2, "b", Some("10.0.0.2"))), ("a.1", item("nas", 2, "a", Some("10.0.0.3"))),
            ("b.1", item("nas", 1, "b", Some("10.0.0.9"))), ("b.2", item("web", 3, "b", None)), ("b.2", item("web", 2, "a", Some("10.0.0.4"))),
            ("c.1", item("nas", 1, "c", Some("10.0.0.2"))),
        ];
        let mut first: Option<(Items, BTreeMap<String, String>)> = None;
        // Every order of the seven.
        let mut order: Vec<usize> = (0..all.len()).collect();
        let mut count = 0;
        loop {
            let mut items = Items::new();
            for i in &order {
                merge(&mut items, Items::from([(all[*i].0.to_string(), all[*i].1.clone())]));
            }
            let shown = view(&items).0;
            match &first {
                None => first = Some((items, shown)),
                Some(f) => assert!(f.0 == items && f.1 == shown, "{order:?}"),
            }
            count += 1;
            // The next one, as the dictionary has them.
            let Some(i) = (0..order.len() - 1).rev().find(|i| order[*i] < order[*i + 1]) else { break };
            let j = (i + 1..order.len()).rev().find(|j| order[*j] > order[i]).unwrap();
            order.swap(i, j);
            order[i + 1..].reverse();
        }
        assert_eq!(count, 5040);
        let (items, shown) = first.unwrap();
        // a.1 as b changed it last; c.1 is the same machine; b.1 is another one of that name; web is deleted.
        assert_eq!(items["a.1"].v.as_ref().unwrap()["hostName"], "10.0.0.2");
        assert_eq!(shown, BTreeMap::from([("nas".into(), "a.1".into()), ("nas@b".into(), "b.1".into())]));
    }

    #[test]
    fn two_services() {
        let (mut a, mut b) = (One::new("a", &[("nas", e("10.0.0.1")), ("web", e("10.0.0.2"))]), One::new("b", &[("gpu", e("10.0.0.3"))]));
        a.meets(&mut b);
        assert_eq!(a.names(), ["gpu", "nas", "web"]);
        assert_eq!(a.list, b.list);
        // Changed on one, deleted on the other, and a new one.
        a.list.get_mut("nas").unwrap().insert("color".into(), "red".into());
        b.list.remove("web");
        b.list.insert("db".into(), e("10.0.0.5"));
        a.look();
        b.look();
        a.meets(&mut b);
        assert_eq!(a.names(), ["db", "gpu", "nas"]);
        assert_eq!(a.list, b.list);
        assert_eq!(b.list["nas"]["color"], "red");
        // Both change the same one while they are apart: the one that changed it more often.
        a.list.get_mut("gpu").unwrap().insert("color".into(), "green".into());
        a.look();
        a.list.get_mut("gpu").unwrap().insert("color".into(), "blue".into());
        a.look();
        b.list.get_mut("gpu").unwrap().insert("user".into(), "ml".into());
        b.look();
        a.meets(&mut b);
        assert_eq!(a.list, b.list);
        assert!(a.list["gpu"]["color"] == "blue" && a.list["gpu"]["user"] == "lin");
        // Nothing is said twice: once they are alike, a look changes nothing.
        assert!(!a.look().news && !b.look().news);
        // Deleted, and made again under the same name on the other one.
        a.list.remove("db");
        a.look();
        a.meets(&mut b);
        assert_eq!(b.names(), ["gpu", "nas"]);
        b.list.insert("db".into(), e("10.0.0.6"));
        b.look();
        a.meets(&mut b);
        assert_eq!(a.list["db"]["hostName"], "10.0.0.6");
    }

    #[test]
    fn two_of_one_name() {
        // The same machine on both: one. Another machine of that name: both stay, and the one
        // that comes into the network gives the name.
        let (mut a, mut b) = (One::new("a", &[("nas", e("10.0.0.1")), ("web", e("10.0.0.2"))]), One::new("b", &[("nas", e("192.168.1.5")), ("web", e("10.0.0.2"))]));
        b.kept.joined();
        a.meets(&mut b);
        assert_eq!(a.names(), ["nas", "nas@b", "web"]);
        assert_eq!(a.list, b.list);
        assert!(a.list["nas"]["hostName"] == "10.0.0.1" && a.list["nas@b"]["hostName"] == "192.168.1.5");
        // Of the doubles only one is left among the items that count.
        let live = |o: &One, name: &str| o.kept.items.values().filter(|i| i.name == name && i.v.is_some()).count();
        assert!(live(&a, "web") == 1 && live(&b, "web") == 1);
        // A third one has neither, and hears of them in the other order.
        let mut c = One::new("c", &[]);
        c.meets(&mut b);
        c.meets(&mut a);
        assert_eq!(c.list, a.list);
        // The one with the other name is deleted: the first is not back under it.
        c.list.remove("nas@b");
        c.look();
        c.meets(&mut a);
        c.meets(&mut b);
        assert_eq!(b.names(), ["nas", "web"]);
        assert_eq!(a.list, b.list);
    }

    #[test]
    fn what_a_server_had_gives_way() {
        // A server that is in a network when it first says its list (after an update): what
        // the others say of the same machine counts, whoever is heard first.
        let entry = |jump: &str| { let mut v = e("10.0.0.5"); v.insert("proxyJump".into(), jump.into()); v };
        for mac_first in [true, false] {
            let mut hub = One { id: "z-hub", kept: Kept::default(), list: said(&[("inner", e("10.0.0.5"))]).list, fixed: BTreeSet::new(), yields: true };
            let mut mac = Kept::default();
            let mine = said(&[("inner", entry("lin@gate.example"))]);
            if mac_first {
                mac.tell("a-mac", "mac", &mine, &asks(None));
                hub.look();
            } else {
                hub.look();
                merge(&mut mac.items, hub.kept.items.clone());
                mac.tell("a-mac", "mac", &mine, &asks(None));
            }
            merge(&mut hub.kept.items, mac.items.clone());
            hub.look();
            merge(&mut mac.items, hub.kept.items.clone());
            let told = mac.tell("a-mac", "mac", &mine, &asks(None));
            assert_eq!(told.list["inner"]["proxyJump"], "lin@gate.example", "{mac_first}");
            assert_eq!(hub.list["inner"]["proxyJump"], "lin@gate.example", "{mac_first}");
            assert_eq!(hub.kept.items.values().filter(|i| i.v.is_some()).count(), 1);
        }
    }

    #[test]
    fn of_its_own_ssh_config() {
        // It is called so here, whatever the network makes of it; the other one of that name
        // is here with where it was made.
        let mut a = One::new("a", &[("nas", e("10.0.0.1"))]);
        let mut b = One { id: "b", kept: Kept::default(), list: said(&[("nas", e("192.168.1.5"))]).list, fixed: BTreeSet::from(["nas".to_string()]), yields: true };
        b.look();
        a.meets(&mut b);
        assert_eq!(a.names(), ["nas", "nas@b"]);
        assert_eq!(b.names(), ["nas", "nas@a"]);
        assert!(b.list["nas"]["hostName"] == "192.168.1.5" && b.list["nas@a"]["hostName"] == "10.0.0.1");
        // Its colour is changed elsewhere, and so it is here; and the other way round.
        a.list.get_mut("nas@b").unwrap().insert("color".into(), "green".into());
        a.look();
        b.list.get_mut("nas@a").unwrap().insert("color".into(), "blue".into());
        b.look();
        a.meets(&mut b);
        assert!(b.list["nas"]["color"] == "green" && a.list["nas"]["color"] == "blue");
        assert_eq!(a.list["nas"]["hostName"], "10.0.0.1");
        assert!(!a.look().news && !b.look().news);
        // Deleted elsewhere: it stays here, where the ssh config has it, and away from the
        // others until it is another.
        a.list.remove("nas@b");
        a.look();
        a.meets(&mut b);
        assert_eq!(a.names(), ["nas"]);
        b.list.insert("nas".into(), { let mut v = e("192.168.1.5"); v.insert("color".into(), "green".into()); v });
        b.look();
        a.meets(&mut b);
        assert_eq!(a.names(), ["nas"]);
        b.list.insert("nas".into(), e("192.168.1.6"));
        b.look();
        a.meets(&mut b);
        assert_eq!(a.names(), ["nas", "nas@b"]);
    }

    #[test]
    fn called_otherwise() {
        let (mut a, mut b) = (One::new("a", &[("nas", { let mut v = e("10.0.0.1"); v.insert("color".into(), "red".into()); v })]), One::new("b", &[]));
        a.meets(&mut b);
        // By whoever uses it there: the same item.
        let v = a.list.remove("nas").unwrap();
        a.list.insert("store".into(), v);
        a.kept.renamed("a", "nas", "store");
        assert!(!a.look().renamed.iter().any(|_| true));
        merge(&mut b.kept.items, a.kept.items.clone());
        let t = b.kept.tell("b", "b", &Said { list: b.list.clone(), ..Default::default() }, &direct(false));
        assert_eq!(t.renamed, [("nas".to_string(), "store".to_string())]);
        assert_eq!(t.list.keys().collect::<Vec<_>>(), ["store"]);
        assert_eq!(a.kept.items.len(), 1);
    }

    #[test]
    fn carterm_says_when_its_list_is_so() {
        // Another service has changed a machine. Until carTerm has said that its list is as
        // it was told, what it says is not taken for a change of its own.
        let mut other = One::new("b", &[]);
        let mut k = Kept::default();
        let mine = said(&[("nas", e("10.0.0.1"))]);
        let first = k.tell("a", "mac", &mine, &asks(None));
        assert!(first.news && first.list == mine.list && first.borns.len() == 1);
        merge(&mut other.kept.items, k.items.clone());
        other.look();
        other.list.get_mut("nas").unwrap().insert("remoteCommand".into(), "htop".into());
        other.look();
        merge(&mut k.items, other.kept.items.clone());
        let second = k.tell("a", "mac", &mine, &asks(Some(&first.mark)));
        assert!(!second.news && second.list["nas"]["remoteCommand"] == "htop");
        // It has not come to it yet, and says the same again; meanwhile it is changed once more.
        other.list.get_mut("nas").unwrap().insert("remoteCommand".into(), "top".into());
        other.look();
        merge(&mut k.items, other.kept.items.clone());
        let again = k.tell("a", "mac", &mine, &asks(Some(&first.mark)));
        assert!(!again.news && again.list["nas"]["remoteCommand"] == "top");
        // Its list is as the answer before the last said: that is no change of its own either.
        let as_second = said(&[("nas", second.list["nas"].clone())]);
        let then = k.tell("a", "mac", &as_second, &asks(Some(&second.mark)));
        assert!(!then.news && then.list["nas"]["remoteCommand"] == "top");
        // The user says no: its list stays, and that is a change of its own.
        let third = k.tell("a", "mac", &as_second, &asks(Some(&then.mark)));
        assert!(third.news && third.list["nas"]["remoteCommand"] == "htop");
        merge(&mut other.kept.items, k.items.clone());
        other.look();
        assert_eq!(other.list["nas"]["remoteCommand"], "htop");
        // One that it cannot say anything of just now is as it was.
        let held = Said { hold: BTreeSet::from(["nas".to_string()]), ..Default::default() };
        let fourth = k.tell("a", "mac", &held, &asks(Some(&third.mark)));
        assert!(!fourth.news && fourth.list.contains_key("nas"));
        // Its list is gone as a whole: nothing is deleted.
        let lost = Said { lost: true, ..Default::default() };
        let fifth = k.tell("a", "mac", &lost, &asks(Some(&fourth.mark)));
        assert!(!fifth.news && fifth.list.contains_key("nas"));
        // What the list here cannot have is not its to delete.
        merge(&mut k.items, Items::from([("b.x".to_string(), Item { name: "odd".into(), at: "b".into(), n: 1, by: "b".into(), v: Some(e("10.9.9.9")), was: String::new() })]));
        let no: &dyn Fn(&str, &Entry) -> bool = &|n, _| n != "odd";
        let sixth = k.tell("a", "mac", &mine, &How { seen: Some(&fifth.mark), direct: true, yields: false, can: no });
        assert!(!sixth.list.contains_key("odd"));
        let seventh = k.tell("a", "mac", &said(&[("nas", sixth.list["nas"].clone())]), &How { seen: None, direct: true, yields: false, can: no });
        assert!(!seventh.news && k.items["b.x"].v.is_some());
    }

    #[test]
    fn a_servers_files() {
        let hosts = json!({
            "nas": { "hostName": "10.0.0.1", "port": 22, "theme": "dracula", "identityFile": "~/.ssh/id" },
            "web": { "color": "red" },
            "near": { "color": "blue" },
            "here": { "color": "green" },
            "box": { "hostName": "localhost" }, "vm": { "hostName": "127.0.0.1", "port": 2222, "proxyJump": "nas" },
            "far": { "hostName": "10.0.0.7", "proxy": "nc %h %p" }, "paged": { "hostName": "10.0.0.77", "service": "https://paged.example" },
            "gate": { "hostName": "10.0.0.6", "port": 2200, "proxyJump": "bastion.lan" },
            "jump": { "hostName": "10.0.0.8", "user": "ops", "proxyJump": "gate,web,fd7a:115c::9,[fd7a:115c::a]:2201", "remoteLang": "" },
            "docker:x": {}, "a b": { "hostName": "10.0.0.9" },
        });
        let aliases = json!({ "web": { "hostName": "203.0.113.20", "user": "deploy", "port": 2222 }, "here": { "hostName": "10.0.0.99" } });
        let (hosts, aliases) = (hosts.as_object().unwrap(), aliases.as_object().unwrap());
        let s = said_of(hosts, aliases, "here", "lin");
        assert_eq!(s.list.keys().collect::<Vec<_>>(), ["gate", "jump", "nas", "vm", "web"]);
        // One on the loopback address of another machine is that machine's to get to.
        assert_eq!(Value::Object(s.list["vm"].clone()), json!({ "hostName": "127.0.0.1", "port": 2222, "user": "lin", "proxyJump": "lin@10.0.0.1" }));
        assert_eq!(Value::Object(s.list["nas"].clone()), json!({ "hostName": "10.0.0.1", "user": "lin" }));
        assert_eq!(Value::Object(s.list["web"].clone()), json!({ "hostName": "203.0.113.20", "user": "deploy", "port": 2222, "color": "red", "from": "here" }));
        // Those on the way as addresses, and of the first its own way.
        assert_eq!(s.list["gate"]["proxyJump"], "lin@bastion.lan");
        assert_eq!(s.list["jump"]["proxyJump"], "lin@bastion.lan,lin@10.0.0.6:2200,deploy@203.0.113.20:2222,lin@[fd7a:115c::9],lin@[fd7a:115c::a]:2201");
        assert_eq!(s.list["jump"]["remoteLang"], "");
        // What it says nothing of keeps its name here, and is nobody's to delete.
        assert_eq!(s.fixed.iter().map(String::as_str).collect::<Vec<_>>(), ["a b", "box", "docker:x", "far", "near", "paged", "web"]);
        assert_eq!(s.hold.iter().map(String::as_str).collect::<Vec<_>>(), ["a b", "box", "docker:x", "far", "near", "paged"]);
        // This machine itself, once somebody has said where it is.
        let mut with_me = hosts.clone();
        with_me.insert("here".into(), json!({ "color": "green", "hostName": "10.0.0.99", "serviceId": "id-of-here", "font": "Menlo", "later": [1] }));
        let s2 = said_of(&with_me, aliases, "here", "lin");
        // What a newer service says of a machine is kept as it is.
        assert_eq!(Value::Object(s2.list["here"].clone()), json!({ "hostName": "10.0.0.99", "user": "lin", "color": "green", "serviceId": "id-of-here", "later": [1] }));

        // What is told comes into the file, and nothing else of it is touched.
        let mut told = Told { list: s.list.clone(), ..Default::default() };
        assert_eq!(written(hosts, &s, &told, "here"), None);
        told.list.get_mut("nas").unwrap().insert("color".into(), "orange".into());
        told.list.get_mut("nas").unwrap().insert("user".into(), "root".into());
        told.list.get_mut("web").unwrap().insert("hostName".into(), "198.51.100.1".into());
        told.list.get_mut("web").unwrap().remove("color");
        told.list.insert("new".into(), e("10.0.0.20"));
        told.list.remove("jump");
        let w = written(hosts, &s, &told, "here").unwrap();
        assert_eq!(w["nas"], json!({ "hostName": "10.0.0.1", "port": 22, "theme": "dracula", "identityFile": "~/.ssh/id", "color": "orange", "user": "root" }));
        assert!(!w.contains_key("web") && !w.contains_key("jump"));
        assert_eq!(w["new"], json!({ "hostName": "10.0.0.20", "user": "lin" }));
        assert!(w["far"] == hosts["far"] && w["box"] == hosts["box"] && w["near"] == hosts["near"] && w.contains_key("docker:x") && w["gate"] == hosts["gate"] && w["vm"] == hosts["vm"]);
        // Called otherwise: what only this machine has of it goes along. Two change places.
        let swap = |n: &String| match n.as_str() { "nas" => "gate".to_string(), "gate" => "nas".to_string(), _ => n.clone() };
        let told = Told { list: s.list.iter().map(|(n, v)| (swap(n), v.clone())).collect(), renamed: vec![("nas".into(), "gate".into()), ("gate".into(), "nas".into())], ..Default::default() };
        let w = written(hosts, &s, &told, "here").unwrap();
        assert!(w["gate"]["identityFile"] == "~/.ssh/id" && w["nas"]["port"] == 2200 && w.len() == hosts.len());
        // This machine itself is deleted elsewhere: how it looks stays.
        let told = Told { list: s.list.clone(), ..Default::default() };
        let w = written(&with_me, &s2, &told, "here").unwrap();
        assert_eq!(w["here"], json!({ "color": "green", "font": "Menlo" }));
    }

    #[test]
    fn past_this_machine() {
        let o = own::Own { name: "gate".into(), me: own::machine("gate", &json!({ "hostName": "gate.example", "port": 2200, "alternates": ["10.0.0.6:2200", "100.64.0.6"] })).unwrap(), ..Default::default() };
        let past = |j: &str| o.past_here(j);
        assert_eq!(past("lin@bastion.lan,lin@gate.example:2200"), None);
        assert_eq!(past("lin@bastion.lan,lin@gate.example:2200,ops@10.1.0.1"), Some("ops@10.1.0.1".into()));
        assert_eq!(past("lin@10.0.0.6:2200,ops@10.1.0.1"), Some("ops@10.1.0.1".into()));
        assert_eq!(past("gate,ops@10.1.0.1"), Some("ops@10.1.0.1".into()));
        // Another port, another machine.
        assert_eq!(past("lin@gate.example,ops@10.1.0.1"), Some("lin@gate.example,ops@10.1.0.1".into()));
        assert_eq!(past("lin@100.64.0.6:2200"), None);
        let unknown = own::Own { name: "gate".into(), ..Default::default() };
        assert_eq!(unknown.past_here("lin@gate.example:2200"), Some("lin@gate.example:2200".into()));
    }
}

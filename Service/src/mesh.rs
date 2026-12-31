//! The lines between the services of one network (technical-design.md §23.14). Each tells the
//! others the records it has and the tabs it keeps, and hears theirs: so all come to the same
//! list of members, and when one is suddenly gone the others know what it kept. A line is the
//! other one's own (`/line`, `afar.rs`), after both have shown who they are (`link.rs`). Whoever
//! can, connects; once it stands, both ends speak on it.
use crate::link::{Entry, Standing, link};
use crate::term::Line;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Arc, Condvar, Mutex, Weak};
use std::thread;
use std::time::{Duration, Instant};

/// Said again after so long at the latest: so each end knows that the other is there.
const OFTEN: Duration = Duration::from_secs(30);
/// Not heard of for so long, it is gone.
const SILENCE: Duration = Duration::from_secs(75);

#[derive(Default)]
struct Other {
    /// The tabs it keeps, as it last said them, and when it was last heard.
    tabs: Value,
    heard: Option<Instant>,
    /// Its lines to here, and ours to it.
    theirs: Vec<Weak<Line>>,
    ours: Option<Arc<Line>>,
    /// Somebody is connecting to it; not again before then, waiting so many seconds after that.
    connecting: bool,
    next: Option<Instant>,
    wait: u64,
}

#[derive(Default)]
struct Mesh {
    /// By their ids.
    others: Mutex<BTreeMap<String, Other>>,
    woken: Mutex<bool>,
    wake: Condvar,
    runs: AtomicBool,
}

fn mesh() -> &'static Mesh {
    static MESH: std::sync::OnceLock<Mesh> = std::sync::OnceLock::new();
    MESH.get_or_init(Mesh::default)
}

/// The list of members, or what one of them says of itself, is another now.
pub fn changed() {
    let m = mesh();
    *m.woken.lock().unwrap() = true;
    m.wake.notify_all();
    if link().standing() == Standing::Member && !m.runs.swap(true, SeqCst) {
        thread::spawn(keep);
    }
}

/// The tabs that this service keeps, for the others.
fn tabs() -> Value {
    let all = crate::ALL.get().map(|a| a.all()).unwrap_or_default();
    all.iter().filter(|t| { let n = t.now.lock().unwrap(); n.ended.is_none() && !n.closed }).map(|t| json!(t.listed())).collect()
}
fn says() -> Value {
    json!({ "records": link().all(), "tabs": tabs(), "id": link().who().map(|w| w.0) })
}

/// What the others keep, as far as it is known here: for a page that has not seen them itself.
pub fn known() -> Value {
    let o = mesh().others.lock().unwrap();
    o.iter().filter(|(_, o)| o.heard.is_some()).map(|(id, o)| (id.clone(), json!({ "tabs": o.tabs, "ago": o.heard.map_or(0, |h| h.elapsed().as_secs()), "here": o.heard.is_some_and(|h| h.elapsed() < SILENCE) && (o.ours.is_some() || o.theirs.iter().any(|l| l.strong_count() > 0)) }))).collect::<serde_json::Map<_, _>>().into()
}

/// Another member says what it knows, on its line to here; it is told what is known here.
/// `from`: its id, if the line comes from another machine.
pub fn met(line: &Arc<Line>, from: Option<&str>, records: Vec<Entry>, tabs: Option<Value>) {
    link().take(records);
    // Only a service of this network keeps tabs that count.
    let service = from.filter(|f| link().members().iter().any(|m| m.service && m.id == *f));
    if let Some(id) = service {
        let mut all = mesh().others.lock().unwrap();
        let o = all.entry(id.into()).or_default();
        o.heard = Some(Instant::now());
        if let Some(t) = tabs {
            o.tabs = t;
        }
        o.theirs.retain(|l| l.strong_count() > 0);
        if !o.theirs.iter().any(|l| l.upgrade().is_some_and(|l| Arc::ptr_eq(&l, line))) {
            o.theirs.push(Arc::downgrade(line));
        }
    }
    let mut a = says();
    a["t"] = "met".into();
    line.json(&a);
}

/// Looks after the lines for as long as this service is in a network: says what is new on
/// each, and connects to those that it is to connect to.
fn keep() {
    let m = mesh();
    let (mut said, mut at) = (Value::Null, Instant::now());
    loop {
        {
            let w = m.woken.lock().unwrap();
            let mut w = if *w { w } else { m.wake.wait_timeout(w, Duration::from_secs(1)).unwrap().0 };
            *w = false;
        }
        if link().standing() != Standing::Member {
            let mut all = m.others.lock().unwrap();
            all.values().filter_map(|o| o.ours.as_ref()).for_each(|l| _ = l.socket.shutdown(std::net::Shutdown::Both));
            all.clear();
            m.runs.store(false, SeqCst);
            return;
        }
        let now = says();
        let news = now != said || at.elapsed() > OFTEN;
        let members = link().members();
        let mine = link().who().map(|w| w.0).unwrap_or_default();
        let mut all = m.others.lock().unwrap();
        // Whoever is no member any more has no line: it hears why, and that is the last.
        all.retain(|id, o| {
            let stays = members.iter().any(|m| m.service && m.id == *id);
            if !stays {
                let mut a = now.clone();
                for (l, word) in o.ours.iter().cloned().map(|l| (l, "meet")).chain(o.theirs.iter().filter_map(Weak::upgrade).map(|l| (l, "met"))) {
                    a["t"] = word.into();
                    l.json(&a);
                    let _ = l.socket.shutdown(std::net::Shutdown::Write);
                }
            }
            stays
        });
        for o in all.values_mut() {
            o.theirs.retain(|l| l.strong_count() > 0);
            if o.heard.is_some_and(|h| h.elapsed() > SILENCE) {
                if let Some(l) = o.ours.take() {
                    let _ = l.socket.shutdown(std::net::Shutdown::Both);
                }
            }
            if news {
                let mut a = now.clone();
                if let Some(l) = &o.ours {
                    a["t"] = "meet".into();
                    l.json(&a);
                }
                a["t"] = "met".into();
                o.theirs.iter().filter_map(Weak::upgrade).for_each(|l| _ = l.json(&a));
            }
        }
        if news {
            (said, at) = (now, Instant::now());
        }
        // Whoever can be reached and has no line with us. One line is enough: the one with the
        // larger id gives the other a moment to come first, and of two lines it ends its own.
        #[cfg(unix)]
        for s in members.iter().filter(|s| s.service && s.id != mine && !s.id.is_empty() && !s.url.is_empty()) {
            let first = !all.contains_key(&s.id);
            let o = all.entry(s.id.clone()).or_default();
            if first && mine > s.id {
                o.next = Some(Instant::now() + Duration::from_secs(3));
            }
            let theirs = o.theirs.iter().any(|l| l.strong_count() > 0);
            if theirs && mine > s.id {
                if let Some(l) = o.ours.take() {
                    let _ = l.socket.shutdown(std::net::Shutdown::Both);
                }
            }
            if o.ours.is_some() || theirs || o.connecting || o.next.is_some_and(|n| n > Instant::now()) {
                continue;
            }
            o.connecting = true;
            let s = s.clone();
            thread::spawn(move || {
                let r = dial::line(&s);
                let mut all = mesh().others.lock().unwrap();
                let o = all.entry(s.id.clone()).or_default();
                o.connecting = false;
                match r {
                    Ok(l) => {
                        (o.ours, o.wait, o.next) = (Some(l.clone()), 0, None);
                        drop(all);
                        dial::hears(&s.id, &l);
                    }
                    Err(e) => {
                        o.wait = (o.wait * 2).clamp(2, 60);
                        o.next = Some(Instant::now() + Duration::from_secs(o.wait));
                        crate::log(&format!("mesh: {}: {e}", s.name), false);
                    }
                }
            });
        }
    }
}

/// Our own line to another service.
#[cfg(unix)]
mod dial {
    use super::*;
    use crate::link::Member;
    use crate::wire::{Frame, Incoming};
    use crate::{at, sys};
    use std::io::{self, Write};

    /// Our passes there, by its id: until it forgets them.
    static PASSES: Mutex<BTreeMap<String, String>> = Mutex::new(BTreeMap::new());

    fn refused(why: &str) -> io::Error {
        io::Error::new(io::ErrorKind::PermissionDenied, why.to_string())
    }
    /// Both show who they are; then it gives a pass that is good there.
    fn pass(to: &Member) -> io::Result<String> {
        let (mine, nonce) = (link().key()?, sys::hex(&sys::random::<16>()));
        let (h, said) = at::asks(&to.url, "POST /api/greet", None, Some(json!({ "key": mine, "nonce": nonce })), 8)?;
        let g: Value = serde_json::from_str(&said).unwrap_or_default();
        let (Some(key), Some(theirs), Some(sig)) = (g["key"].as_str(), g["nonce"].as_str(), g["sig"].as_str()) else { return Err(refused(&format!("it does not greet: {}", h.lines().next().unwrap_or_default()))) };
        if !at::is(&h, "200") || key != to.key || !link().greeted(key, &nonce, sig) {
            return Err(refused("somebody else answers there"));
        }
        let ours = link().answer(key, theirs)?;
        // It may not have heard of us yet: the record that lets us in is among these.
        let records: Vec<Entry> = link().all().into_iter().filter(|e| e.what != "said" && (e.key == mine || e.what == "found")).collect();
        let (h, said) = at::asks(&to.url, "POST /api/pass", None, Some(json!({ "key": mine, "nonce": theirs, "sig": ours, "records": records })), 8)?;
        let p: Value = serde_json::from_str(&said).unwrap_or_default();
        // Taken away: the records that say so come along.
        link().take(serde_json::from_value(p["records"].clone()).unwrap_or_default());
        p["pass"].as_str().filter(|_| at::is(&h, "200")).map(String::from).ok_or_else(|| refused(&format!("it does not let us in: {}", p["error"].as_str().unwrap_or("?"))))
    }
    pub fn line(to: &Member) -> io::Result<Arc<Line>> {
        let had = PASSES.lock().unwrap().get(&to.id).cloned();
        let connect = |pass: &str| -> io::Result<Option<Arc<Line>>> {
            let (mut s, host) = at::port(&to.url, 10)?;
            s.write_all(format!("GET /line HTTP/1.1\r\nHost: {host}\r\nAuthorization: Bearer {pass}\r\nConnection: Upgrade\r\nUpgrade: carterm\r\n\r\n").as_bytes())?;
            let h = at::head(&mut s, 10)?;
            if at::is(&h, "401") {
                return Ok(None);
            }
            if !at::is(&h, "101") {
                return Err(io::Error::new(io::ErrorKind::NotConnected, format!("no service there: {}", h.lines().next().unwrap_or_default())));
            }
            Ok(Some(Line::new(s)))
        };
        if let Some(l) = had.as_deref().map(connect).transpose()?.flatten() {
            return Ok(l);
        }
        let new = pass(to)?;
        PASSES.lock().unwrap().insert(to.id.clone(), new.clone());
        connect(&new)?.ok_or_else(|| refused("its pass does not count"))
    }
    /// Until it ends.
    pub fn hears(id: &str, line: &Arc<Line>) {
        let Ok(copy) = line.socket.try_clone() else { return };
        let mut from = Incoming::new(copy);
        let mut a = says();
        a["t"] = "meet".into();
        line.json(&a);
        while let Some(f) = from.frame() {
            let Frame::Json(j) = f else { continue };
            let v: Value = serde_json::from_slice(&j).unwrap_or_default();
            if v["t"] != "met" {
                continue;
            }
            link().take(serde_json::from_value(v["records"].clone()).unwrap_or_default());
            let mut all = mesh().others.lock().unwrap();
            let Some(o) = all.get_mut(id) else { break };
            o.heard = Some(Instant::now());
            if !v["tabs"].is_null() {
                o.tabs = v["tabs"].clone();
            }
        }
        let _ = line.socket.shutdown(std::net::Shutdown::Both);
        if let Some(o) = mesh().others.lock().unwrap().get_mut(id) {
            if o.ours.as_ref().is_some_and(|l| Arc::ptr_eq(l, line)) {
                o.ours = None;
                (o.wait, o.next) = (2, Some(Instant::now() + Duration::from_secs(2)));
            }
        }
        changed();
    }
}

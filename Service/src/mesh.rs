//! The lines between the services of one network (technical-design.md §23.14). Each tells the
//! others the records it has and the tabs it keeps, and hears theirs: so all come to the same
//! list of members, and when one is suddenly gone the others know what it kept. A line is the
//! other one's own (`/line`, `afar.rs`), after both have shown who they are (`link.rs`). Whoever
//! can, connects; once it stands, both ends speak on it.
use crate::link::{Entry, Standing, link};
use crate::term::Line;
use crate::wire::{Incoming, Tell};
use crate::{api, consent, scripts};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::io::{self, Read, Write};
use std::sync::{Arc, Condvar, Mutex, Weak, mpsc};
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
    /// Which carTerm it is of; empty: one of before 0.22 does not say.
    version: String,
    /// A carTerm is there, which has windows (§24.3).
    desk: bool,
    /// Its lines to here, and ours to it.
    theirs: Vec<Weak<Line>>,
    ours: Option<Arc<Line>>,
    /// Somebody is connecting to it; not again before then, waiting so many seconds after that.
    /// (On Windows nobody does: there it waits for the others to come, §23.14.)
    #[cfg_attr(windows, allow(dead_code))]
    connecting: bool,
    #[cfg_attr(windows, allow(dead_code))]
    next: Option<Instant>,
    #[cfg_attr(windows, allow(dead_code))]
    wait: u64,
}
impl Other {
    /// It has a line with us and was heard of lately.
    fn here(&self) -> bool {
        self.heard.is_some_and(|h| h.elapsed() < SILENCE) && (self.ours.is_some() || self.theirs.iter().any(|l| l.strong_count() > 0))
    }
}

/// What a member says of itself and of what it knows (`Ask::Meet`).
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Heard {
    records: Vec<Entry>,
    /// The tabs that it keeps, and where their programs hang.
    tabs: Option<Value>,
    /// The machines of the network, as it has them (`machines.rs`).
    machines: Option<Value>,
    /// Which carTerm it is of.
    version: String,
    /// Whether that is there, and what programs ask the user there (`consent.rs`).
    desk: bool,
    asks: Value,
    /// The scripts that it has (`scripts.rs`).
    scripts: Value,
}

#[derive(Default)]
struct Mesh {
    /// By their ids.
    others: Mutex<BTreeMap<String, Other>>,
    woken: Mutex<bool>,
    wake: Condvar,
    runs: AtomicBool,
    /// On a Mac: the tabs that carTerm says it keeps. Its service knows only their programs.
    keeps: Mutex<Value>,
    /// carTerm's lines that hear of every change, and what they were told last.
    watch: Mutex<(Vec<Weak<Line>>, Value)>,
    /// Which of the others were here when the pages last heard of it.
    here: Mutex<Vec<String>>,
    /// On a Mac: which carTerm this is, as that says. Elsewhere it stands beside the program.
    version: Mutex<String>,
}

fn mesh() -> &'static Mesh {
    static MESH: std::sync::OnceLock<Mesh> = std::sync::OnceLock::new();
    MESH.get_or_init(Mesh::default)
}

/// The list of members, or what one of them says of itself, or what this one keeps, is another
/// now.
pub fn changed() {
    let m = mesh();
    *m.woken.lock().unwrap() = true;
    m.wake.notify_all();
    if link().standing() == Standing::Member && !m.runs.swap(true, SeqCst) {
        thread::spawn(keep);
    }
    tell();
}

/// The tabs that this service keeps, for the others: each with what its program hangs on
/// (`hangs`), how often it has gone from one service to another (`times`), and the way to its
/// machine (`entry`).
fn tabs() -> Value {
    let web = crate::web::web();
    if web.is_a_server() || web.is_alone() {
        return web.away.kept();
    }
    // Those of them whose programs are still there.
    let all = crate::ALL.get();
    let runs = |id: &str| all.and_then(|a| a.term(id)).is_some_and(|t| t.now.lock().unwrap().ended.is_none());
    mesh().keeps.lock().unwrap().as_array().into_iter().flatten().filter(|t| t["id"].as_str().is_some_and(runs)).cloned().collect()
}
fn says() -> Value {
    let mut a = json!({ "records": link().all(), "tabs": tabs(), "id": link().who().map(|w| w.0), "machines": crate::machines::state(), "desk": api::has_desk(), "asks": consent::ours(), "scripts": scripts::mark() });
    let v = version();
    if !v.is_empty() {
        a["version"] = v.into();
    }
    a
}
/// Which carTerm this service is of. Not in the signed records: a service of before would take
/// those for forged.
fn version() -> String {
    static BESIDE: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    let told = mesh().version.lock().unwrap().clone();
    if told.is_empty() { BESIDE.get_or_init(crate::setup::version).clone() } else { told }
}
pub fn is_version(v: String) {
    if !v.is_empty() && std::mem::replace(&mut *mesh().version.lock().unwrap(), v.clone()) != v {
        changed();
    }
}

/// carTerm says what this Mac keeps.
pub fn keeps(tabs: Value) {
    *mesh().keeps.lock().unwrap() = tabs;
    changed();
}
/// carTerm hears of the network on this line, now and whenever something is another.
pub fn watch(line: &Arc<Line>) {
    let mut w = mesh().watch.lock().unwrap();
    w.0.retain(|l| l.strong_count() > 0);
    w.0.push(Arc::downgrade(line));
    line.json(&told(false));
}
/// Who is in the network, what the others keep, and which of this one's tabs another one has
/// taken over (`handed`: carTerm lets go of those). `records`: with all records.
pub fn told(records: bool) -> Value {
    let mut m = link().told(records);
    (m["known"], m["handed"]) = (known(), handed().into_iter().map(|(tab, to)| json!({ "tab": tab, "to": to })).collect());
    // The machines of the network are others than before: carTerm asks for them (`machines.rs`).
    m["machines"] = crate::machines::mark().into();
    m
}
fn tell() {
    // The pages go to one that is back at once, without waiting for their own next try.
    let here: Vec<String> = mesh().others.lock().unwrap().iter().filter(|(_, o)| o.here()).map(|(id, _)| id.clone()).collect();
    if std::mem::replace(&mut *mesh().here.lock().unwrap(), here.clone()) != here {
        crate::web::web().others_changed();
    }
    let mut w = mesh().watch.lock().unwrap();
    w.0.retain(|l| l.strong_count() > 0);
    if w.0.is_empty() {
        return;
    }
    let mut now = told(false);
    // How long ago is another number every second.
    now["known"].as_object_mut().into_iter().flatten().for_each(|(_, o)| o["ago"] = Value::Null);
    if now != w.1 {
        w.1 = now;
        let m = told(false);
        w.0.iter().filter_map(Weak::upgrade).for_each(|l| _ = l.json(&m));
    }
}

/// How often that tab has changed hands, by the word of the service that keeps it.
pub fn times_of(service: &str, tab: &str) -> Option<u64> {
    let o = mesh().others.lock().unwrap();
    o.get(service)?.tabs.as_array()?.iter().find(|t| t["id"].as_str().is_some_and(|i| i.eq_ignore_ascii_case(tab))).map(|t| t["times"].as_u64().unwrap_or(0))
}
/// The tabs of this service that another one has as well, and has more right to: it has taken
/// them over. Of two that took the same one at the same time, that with the larger id has it.
fn handed() -> Vec<(String, String)> {
    let (ours, mine) = (tabs(), link().who().map(|w| w.0).unwrap_or_default());
    let o = mesh().others.lock().unwrap();
    ours.as_array().into_iter().flatten().filter_map(|t| {
        let (id, times) = (t["id"].as_str()?, t["times"].as_u64().unwrap_or(0));
        let to = o.iter().find(|(other, o)| o.tabs.as_array().into_iter().flatten().any(|x| x["id"].as_str().is_some_and(|i| i.eq_ignore_ascii_case(id)) && { let n = x["times"].as_u64().unwrap_or(0); n > 0 && (n > times || n == times && **other > mine) }))?;
        Some((id.to_string(), to.0.clone()))
    }).collect()
}
/// What another service has taken over is let go of here. With carTerm there, it does that.
fn let_go() {
    let web = crate::web::web();
    if !(web.is_a_server() || web.is_alone()) {
        return;
    }
    let gone: Vec<_> = handed().into_iter().filter(|(tab, to)| {
        crate::log(&format!("mesh: {to} has taken tab {tab} over"), false);
        web.away.let_go(tab)
    }).collect();
    if !gone.is_empty() {
        web.tabs_changed();
    }
}

/// Returns a cached member pass for the service at `url`, fetching a new one only when missing or `fresh` (§25.3).
#[cfg(unix)]
pub fn member_pass(url: &str, fresh: bool) -> io::Result<String> {
    let target = url.trim_end_matches('/');
    let m = link()
        .members()
        .into_iter()
        .find(|m| m.service && !m.url.is_empty() && m.url.trim_end_matches('/') == target)
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "not a member service"))?;
    dial::member_pass(&m, fresh)
}

/// What a service that keeps a tab says of it, to one that takes it over.
pub struct Given {
    pub times: u64,
    /// Where its shell is.
    pub cwd: Option<String>,
    pub grid: (i64, i64),
    pub picture: Vec<u8>,
}
/// Asks it, if there is a way to it from here.
pub fn give(from: &str, tab: &str) -> Option<Given> {
    #[cfg(unix)]
    return dial::give(link().members().iter().find(|m| m.service && m.id == from && !m.url.is_empty())?, tab);
    // Nobody connects from Windows yet: it takes what the page knows.
    #[cfg(windows)]
    {
        let _ = (from, tab);
        None
    }
}

/// What the others keep, as far as it is known here: for a page that has not seen them itself.
pub fn known() -> Value {
    let o = mesh().others.lock().unwrap();
    let one = |o: &Other| {
        let mut a = json!({ "tabs": o.tabs, "ago": o.heard.map_or(0, |h| h.elapsed().as_secs()), "here": o.here() });
        if o.desk && o.here() {
            a["desk"] = true.into();
        }
        if !o.version.is_empty() {
            a["version"] = o.version.clone().into();
        }
        a
    };
    o.iter().filter(|(_, o)| o.heard.is_some()).map(|(id, o)| (id.clone(), one(o))).collect::<serde_json::Map<_, _>>().into()
}

/// Another member says what it knows, on its line to here; it is told what is known here.
/// `from`: its id, if the line comes from another machine.
pub fn met(line: &Arc<Line>, from: Option<&str>, h: Heard) {
    hears(from, h, |o| {
        o.theirs.retain(|l| l.strong_count() > 0);
        if !o.theirs.iter().any(|l| l.upgrade().is_some_and(|l| Arc::ptr_eq(&l, line))) {
            o.theirs.push(Arc::downgrade(line));
        }
    });
    let mut a = says();
    a["t"] = "met".into();
    line.json(&a);
}
/// On whichever line. Only a service of this network keeps tabs that count, and asks anything.
fn hears(from: Option<&str>, h: Heard, more: impl FnOnce(&mut Other)) {
    link().take(h.records);
    let Some(id) = from.filter(|f| link().members().iter().any(|m| m.service && m.id == *f)) else { return };
    if h.machines.as_ref().is_some_and(crate::machines::take) {
        crate::machines::heard();
    }
    {
        let mut all = mesh().others.lock().unwrap();
        let o = all.entry(id.into()).or_default();
        (o.heard, o.version, o.desk) = (Some(Instant::now()), h.version, h.desk);
        if let Some(t) = h.tabs.filter(|t| !t.is_null()) {
            o.tabs = t;
        }
        more(o);
    }
    consent::theirs(id, &h.asks);
    scripts::theirs(id, &h.scripts);
    let_go();
    tell();
}

/// To that one, on a line that there is: what needs no answer.
pub fn send(to: &str, v: &Value) -> bool {
    let line = {
        let all = mesh().others.lock().unwrap();
        all.get(to).and_then(|o| o.ours.clone().or_else(|| o.theirs.iter().find_map(Weak::upgrade)))
    };
    line.is_some_and(|l| l.json(v))
}
/// What `send` has sent, on a line that we have made.
#[cfg(unix)]
fn told_by(id: &str, v: &Value) {
    match v["t"].as_str() {
        Some("answered") => consent::answer(v["id"].as_str().unwrap_or(""), v["n"].as_i64().unwrap_or(-1)),
        Some("script") => scripts::comes(id, v),
        // Nobody connects from there, and somebody there wants to talk to this one.
        Some("wants") => {
            let (id, ticket) = (id.to_string(), v["ticket"].clone());
            thread::spawn(move || {
                let Some(m) = link().members().into_iter().find(|m| m.service && m.id == id) else { return };
                let Ok(l) = dial::line(&m) else { return };
                let Ok(copy) = l.socket.try_clone() else { return };
                // How it greets.
                if Incoming::new(copy).frame().is_none() || !l.json(&json!({ "t": "backs", "ticket": ticket })) {
                    return;
                }
                if let (Ok(s), Some(all)) = (l.socket.try_clone(), crate::ALL.get()) {
                    drop(l);
                    crate::serve(s, all, Some(id));
                }
            });
        }
        _ => {}
    }
}

/// Those that came because they were asked to: the line, and until when it is needed.
type Comes = (Arc<Line>, Incoming, mpsc::Sender<()>);
static TICKETS: Mutex<BTreeMap<String, mpsc::Sender<Comes>>> = Mutex::new(BTreeMap::new());

/// Whoever is on `line` talks to that service from now on, which greets it first: what they say
/// goes by as it is (§24.4). Only for programs of this machine.
pub fn through(to: &str, line: &Arc<Line>, from: &mut Incoming) -> io::Result<()> {
    let away = || io::Error::new(io::ErrorKind::NotConnected, "away");
    let m = link().members().into_iter().find(|m| m.service && m.id == to).ok_or_else(away)?;
    let (far, heard, needed) = comes(&m).ok_or_else(away)?;
    line.json(&Tell::Done);
    let l = line.clone();
    let back = thread::spawn(move || {
        pass(heard, &l.socket);
        let _ = l.socket.shutdown(std::net::Shutdown::Both);
    });
    pass(from, &far.socket);
    let _ = far.socket.shutdown(std::net::Shutdown::Both);
    let _ = back.join();
    drop(needed);
    Ok(())
}
fn pass(mut from: impl Read, mut to: impl Write) {
    let mut b = vec![0; 64 << 10];
    while let Ok(n) = from.read(&mut b) {
        if n == 0 || to.write_all(&b[..n]).is_err() {
            break;
        }
    }
}
fn comes(m: &crate::link::Member) -> Option<(Arc<Line>, Incoming, Option<mpsc::Sender<()>>)> {
    #[cfg(unix)]
    if !m.url.is_empty() {
        let l = dial::line(m).ok()?;
        let from = Incoming::new(l.socket.try_clone().ok()?);
        return Some((l, from, None));
    }
    let ticket = crate::sys::uuid();
    let (tell, told) = mpsc::channel();
    TICKETS.lock().unwrap().insert(ticket.clone(), tell);
    let came = send(&m.id, &json!({ "t": "wants", "ticket": ticket })).then(|| told.recv_timeout(Duration::from_secs(15)).ok()).flatten();
    TICKETS.lock().unwrap().remove(&ticket);
    came.map(|(l, from, needed)| (l, from, Some(needed)))
}
/// It has come; until it is not needed any more.
pub fn backs(ticket: &str, line: &Arc<Line>, from: &mut Incoming) {
    let Some(to) = TICKETS.lock().unwrap().remove(ticket) else { return };
    let Ok(copy) = line.socket.try_clone() else { return };
    let (tell, told) = mpsc::channel();
    if to.send((line.clone(), std::mem::replace(from, Incoming::new(copy)), tell)).is_ok() {
        let _ = told.recv();
    }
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
        #[cfg(unix)]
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
        let mut silent: Vec<String> = vec![];
        for (id, o) in all.iter_mut() {
            o.theirs.retain(|l| l.strong_count() > 0);
            if o.heard.is_some_and(|h| h.elapsed() > SILENCE) {
                silent.push(id.clone());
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
        drop(all);
        silent.iter().for_each(|id| consent::gone(id));
        // One that was not heard of for long is away, for carTerm too.
        tell();
    }
}

/// Our own line to another service.
#[cfg(unix)]
mod dial {
    use super::*;
    use crate::link::Member;
    use crate::wire::Frame;
    use crate::{at, sys};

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
    pub fn member_pass(to: &Member, fresh: bool) -> io::Result<String> {
        if !fresh && let Some(p) = PASSES.lock().unwrap().get(&to.id).cloned() {
            return Ok(p);
        }
        let new = pass(to)?;
        PASSES.lock().unwrap().insert(to.id.clone(), new.clone());
        Ok(new)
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
    /// On a line of its own: the answer, and the picture behind it.
    pub fn give(from: &Member, tab: &str) -> Option<Given> {
        let l = line(from).ok()?;
        let _ = l.socket.set_read_timeout(Some(Duration::from_secs(20)));
        l.json(&json!({ "t": "give", "id": tab }));
        let mut heard = Incoming::new(l.socket.try_clone().ok()?);
        let mut g: Option<(Given, usize)> = None;
        let found = loop {
            match (heard.frame(), g.take()) {
                (Some(Frame::Json(j)), None) => {
                    let v: Value = serde_json::from_slice(&j).unwrap_or_default();
                    match v["t"].as_str() {
                        Some("gave") => {
                            let given = Given { times: v["times"].as_u64().unwrap_or(0), cwd: v["cwd"].as_str().map(String::from), grid: (v["cols"].as_i64().unwrap_or(100), v["rows"].as_i64().unwrap_or(30)), picture: vec![] };
                            match v["length"].as_u64().unwrap_or(0) as usize {
                                0 => break Some(given),
                                n => g = Some((given, n)),
                            }
                        }
                        Some("hello") => {}
                        _ => break None,
                    }
                }
                (Some(Frame::Bytes(b)), Some((given, n))) if b.len() == n => break Some(Given { picture: b, ..given }),
                _ => break None,
            }
        };
        let _ = l.socket.shutdown(std::net::Shutdown::Both);
        found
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
                told_by(id, &v);
                continue;
            }
            if !mesh().others.lock().unwrap().contains_key(id) {
                break;
            }
            super::hears(Some(id), serde_json::from_value(v).unwrap_or_default(), |_| {});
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

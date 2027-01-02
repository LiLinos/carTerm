//! The user's scripts (technical-design.md §24.6): which there are, which of them their user has
//! allowed, the same on every service of the network, and the process that runs them (`lua.rs`).
//! Of two versions of a file the one that was changed more often counts, as with the machines.
use crate::api::{self, By, No, Said, no};
use crate::link::{Standing, link};
use crate::setup::say;
use crate::term::{Line, milliseconds};
use crate::{PLACE, mesh, os, own, sys, web};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::cmp::Reverse;
use std::collections::{BTreeMap, VecDeque};
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant, SystemTime};
use std::{fs, thread};

/// How often the folder is looked at.
const OFTEN: Duration = Duration::from_secs(3);
const LARGE: u64 = 256 << 10;
const MANY: usize = 100;
/// Its process may be started so often within a minute, and again.
const STARTS: usize = 4;
/// So many lines are remembered.
const LINES: usize = 1000;

/// What is known of a file, here and on every other service.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Script {
    hash: String,
    /// How often it was changed, and on which service last.
    times: u64,
    by: String,
    /// Deleted.
    gone: bool,
    /// Its user has read this version; and how often they have said anything of it.
    allowed: bool,
    off: bool,
    said: u64,
}
impl Script {
    fn version(&self) -> (u64, &str, bool) {
        (self.times, &self.hash, self.gone)
    }
    /// The one with the higher counts, on every service.
    fn rank(&self) -> impl Ord + '_ {
        (self.version(), self.said, self.off, self.allowed, Reverse(&self.by))
    }
}

/// What its process says of one that runs.
#[derive(Default)]
struct Live {
    hash: String,
    every: bool,
    commands: Vec<String>,
    events: Vec<String>,
}
type Stamp = (String, Option<SystemTime>, u64);

#[derive(Default)]
struct All {
    begun: bool,
    kept: BTreeMap<String, Script>,
    /// The files as they were when this last looked, and what is in them.
    stamps: Vec<Stamp>,
    texts: BTreeMap<String, String>,
    live: BTreeMap<String, Live>,
    errors: BTreeMap<String, String>,
    line: Option<Arc<Line>>,
    /// Those that wait for the end of a command.
    waits: BTreeMap<u64, mpsc::Sender<Option<String>>>,
    last: u64,
    starts: VecDeque<Instant>,
    log: VecDeque<(u64, u64, String, String)>,
    /// The list, as it was last told.
    told: Value,
}
static ALL: Mutex<Option<All>> = Mutex::new(None);
fn with<R>(f: impl FnOnce(&mut All) -> R) -> R {
    f(ALL.lock().unwrap().get_or_insert_default())
}

/// A carTerm that is being worked on has its own.
fn folder() -> PathBuf {
    match PLACE.get() {
        Some(p) if p.file_name().is_some_and(|n| n.to_string_lossy().ends_with("-debug")) => p.with_file_name("scripts-debug"),
        _ => own::place().join("scripts"),
    }
}
fn is_name(s: &str) -> bool {
    s.len() <= 128 && s.ends_with(".lua") && s.len() > 4 && !s.starts_with('.') && !s.chars().any(|c| c.is_control() || "/\\:*?\"<>|".contains(c))
}
fn me() -> String {
    link().who().map(|w| w.0).unwrap_or_default()
}
fn hash(text: &str) -> String {
    sys::hex(&sys::sha256(text.as_bytes())[..16])
}

pub fn begin() {
    thread::spawn(|| loop {
        look();
        thread::sleep(OFTEN);
    });
}

/// What is in the folder now; nothing is done when that is what it was.
fn look() {
    let mut stamps: Vec<Stamp> = fs::read_dir(folder()).into_iter().flatten().flatten().filter_map(|e| {
        let (n, m) = (e.file_name().into_string().ok()?, fs::metadata(e.path()).ok()?);
        (is_name(&n) && m.is_file() && m.len() <= LARGE).then(|| (n, m.modified().ok(), m.len()))
    }).collect();
    stamps.sort();
    stamps.truncate(MANY);
    let changed = with(|a| {
        let first = !std::mem::replace(&mut a.begun, true);
        if first {
            // `null` is not one.
            a.kept = link().beside("scripts").and_then(|f| fs::read(f).ok()).and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        }
        if !first && stamps == a.stamps {
            return false;
        }
        // Without the folder nobody has deleted them one by one.
        let is_there = folder().is_dir();
        let texts: BTreeMap<String, String> = stamps.iter().filter_map(|s| Some((s.0.clone(), fs::read_to_string(folder().join(&s.0)).ok()?))).collect();
        let (me, before) = (me(), a.kept.clone());
        for (n, t) in &texts {
            let (k, h) = (a.kept.entry(n.clone()).or_default(), hash(t));
            if k.hash != h || k.gone {
                *k = Script { hash: h, times: k.times + 1, by: me.clone(), ..Script::default() };
            }
        }
        // One that cannot be read just now is there all the same.
        for (n, k) in a.kept.iter_mut().filter(|(n, k)| is_there && !k.gone && !stamps.iter().any(|s| s.0 == **n)) {
            if a.texts.contains_key(n) || first {
                *k = Script { hash: String::new(), times: k.times + 1, by: me.clone(), gone: true, ..Script::default() };
            }
        }
        (a.stamps, a.texts) = (stamps, texts);
        keep(a, &before)
    });
    if changed {
        mesh::changed();
    }
    serves();
}
/// true: it is something else than before.
fn keep(a: &All, before: &BTreeMap<String, Script>) -> bool {
    if a.kept == *before {
        return false;
    }
    if let Some(f) = link().beside("scripts") && let Err(e) = own::write(&f, &json!(a.kept).to_string()) {
        crate::log(&format!("scripts: {e}"), true);
    }
    true
}

// The process.

/// Its programs find `carterm` by its name.
fn starts() {
    static ONE: AtomicBool = AtomicBool::new(false);
    if ONE.swap(true, SeqCst) {
        return;
    }
    let now = Instant::now();
    let may = with(|a| {
        a.starts.retain(|s| now.duration_since(*s) < Duration::from_secs(60));
        (a.starts.len() < STARTS).then(|| a.starts.push_back(now)).is_some()
    });
    let program = PathBuf::from(own::program());
    let mut c = std::process::Command::new(&program);
    let home = os::own(&crate::tailscale::home());
    let beside = program.parent().map(|d| [d.join("bin"), d.into(), home.join(".local/bin")]).into_iter().flatten().filter(|d| d.join(format!("carterm{}", std::env::consts::EXE_SUFFIX)).exists());
    let path = std::env::var_os("PATH").filter(|p| !p.is_empty());
    #[cfg(unix)]
    let path = path.or(Some(own::PATH.into()));
    let path = std::env::join_paths(std::env::split_paths(&path.unwrap_or_default()).chain(beside)).unwrap_or_default();
    c.arg("scripts").env("PATH", path).envs(PLACE.get().map(|p| ("CARTERM_AGENT_SOCKET", p))).current_dir(home);
    os::quietly(&mut c).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    let child = may.then(|| c.spawn());
    thread::spawn(move || {
        match child {
            Some(Ok(mut p)) => _ = p.wait(),
            Some(Err(e)) => crate::log(&format!("scripts: {e}"), true),
            None => {}
        }
        let over: Vec<_> = with(|a| {
            (a.line, a.live) = (None, BTreeMap::new());
            std::mem::take(&mut a.waits).into_values().collect()
        });
        over.iter().for_each(|w| _ = w.send(Some(say!("脚本的进程中断了", "the process of the scripts has gone"))));
        ONE.store(false, SeqCst);
        told();
    });
}
/// Which ones run here, and what its process is to be told so that it is so.
fn serves() {
    let (me, members) = (me(), if link().standing() == Standing::Member { link().members().into_iter().filter(|m| m.service).map(|m| m.id).collect() } else { vec![] });
    // By the clock only on one of them: where it was written, as long as that is there.
    let every = |by: &str| members.is_empty() || by == me || !members.iter().any(|m| m == by) && members.iter().min() == Some(&me);
    let (wants, runs) = with(|a| {
        let wanted: BTreeMap<String, (String, bool)> = a.texts.keys().filter_map(|n| Some((n.clone(), a.kept.get(n).filter(|k| k.allowed && !k.off && !k.gone)?))).map(|(n, k)| (n, (k.hash.clone(), every(&k.by)))).collect();
        let Some(line) = a.line.clone() else { return (!wanted.is_empty(), false) };
        let gone: Vec<String> = a.live.iter().filter(|(n, l)| wanted.get(*n).is_none_or(|w| (&w.0, w.1) != (&l.hash, l.every))).map(|(n, _)| n.clone()).collect();
        for n in gone {
            a.live.remove(&n);
            line.json(&json!({ "t": "unload", "file": n }));
        }
        for (n, (hash, every)) in &wanted {
            if !a.live.contains_key(n) {
                a.errors.remove(n);
                a.live.insert(n.clone(), Live { hash: hash.clone(), every: *every, ..Live::default() });
                line.json(&json!({ "t": "load", "file": n, "text": a.texts[n], "every": every }));
            }
        }
        if wanted.is_empty() {
            line.json(&json!({ "t": "end" }));
        }
        (!wanted.is_empty(), true)
    });
    if wants && !runs {
        starts();
    }
    told();
}
/// That line is its, and nobody else's.
pub fn is_served() -> bool {
    with(|a| a.line.as_ref().is_some_and(|l| !l.is_over()))
}

// What is asked.

fn list() -> Value {
    with(|a| a.texts.keys().map(|n| {
        let k = a.kept.get(n).cloned().unwrap_or_default();
        let state = match () { _ if !k.allowed => "new", _ if k.off => "off", _ => "on" };
        json!({ "file": n, "hash": k.hash, "state": state, "commands": a.live.get(n).map(|l| l.commands.clone()).unwrap_or_default(), "error": a.errors.get(n).filter(|_| state == "on") })
    }).collect())
}
fn told() {
    let l = list();
    if with(|a| std::mem::replace(&mut a.told, l.clone()) != l) {
        api::to_desk(desk());
        web::web().says(page());
    }
}
pub fn desk() -> Value {
    json!({ "t": "scripts", "list": list(), "folder": folder() })
}
pub fn page() -> Value {
    json!({ "t": "scripts", "list": list() })
}

pub fn does(verb: &str, by: &By, a: &Value, line: &Arc<Line>) -> Said {
    let text = |k: &str| a[k].as_str().unwrap_or("").to_string();
    if verb == "scripts" {
        look();
        return Ok(json!({ "list": list(), "folder": folder() }));
    }
    let file = text("file");
    match a["do"].as_str() {
        Some("serve") => {
            with(|a| (a.line, a.live) = (Some(line.clone()), BTreeMap::new()));
            serves();
        }
        Some("ready") => {
            let of = |k: &str| a[k].as_array().into_iter().flatten().filter_map(Value::as_str).map(String::from).collect::<Vec<_>>();
            let events = with(|all| {
                if let Some(l) = all.live.get_mut(&file) {
                    (l.commands, l.events) = (of("commands"), of("events"));
                }
                let mut e: Vec<String> = all.live.values().flat_map(|l| l.events.iter().cloned()).collect();
                e.sort();
                e.dedup();
                e
            });
            if a["error"].is_string() {
                broke(&file, &text("error"));
            }
            crate::events::watch(line, events);
            told();
        }
        Some("broke") => {
            broke(&file, &text("error"));
            told();
        }
        Some("log") if by.who == "script" && a["text"].is_string() => notes(&file, &text("text")),
        Some("over") => {
            let to = with(|all| all.waits.remove(&a["id"].as_u64().unwrap_or(0)));
            to.iter().for_each(|t| _ = t.send(a["why"].as_str().map(String::from)));
        }
        Some("run") => {
            let over = command(&file, &text("command"), &a["tab"], &a["text"])?;
            loop {
                match over.recv_timeout(Duration::from_millis(250)) {
                    Ok(None) => break,
                    Ok(Some(why)) => return Err(No("none", why)),
                    Err(mpsc::RecvTimeoutError::Timeout) if !line.is_over() => {}
                    Err(_) => return Err(no("cancelled")),
                }
            }
        }
        Some("log") => {
            let from = a["from"].as_u64().unwrap_or(0);
            return Ok(with(|all| json!({ "next": all.log.back().map_or(0, |l| l.0), "list": all.log.iter().filter(|l| l.0 > from).map(|l| json!({ "at": l.1, "file": l.2, "text": l.3 })).collect::<Vec<_>>() })));
        }
        _ => return Err(no("old")),
    }
    Ok(Value::Null)
}
fn broke(file: &str, why: &str) {
    with(|a| a.errors.insert(file.into(), why.into()));
    notes(file, why);
}
fn notes(file: &str, text: &str) {
    with(|a| {
        let n = a.log.back().map_or(0, |l| l.0) + 1;
        a.log.push_back((n, milliseconds() / 1000, file.into(), text.chars().take(4000).collect()));
        if a.log.len() > LINES {
            a.log.pop_front();
        }
    });
}
/// A command that a script has added, by its name; `file`: of which one, when several have it.
fn command(file: &str, name: &str, tab: &Value, text: &Value) -> Result<mpsc::Receiver<Option<String>>, No> {
    let t = tab.as_str().and_then(|t| api::row(t, false).ok());
    with(|a| {
        let have: Vec<String> = a.live.iter().filter(|(f, l)| (file.is_empty() || *f == file) && l.commands.iter().any(|c| c == name)).map(|(f, _)| f.clone()).collect();
        let [f] = &have[..] else { return Err(if have.is_empty() { no("script") } else { No("script", say!("几个脚本都有这条命令：{}", "several scripts have this command: {}", have.join(", "))) }) };
        let line = a.line.clone().ok_or(no("script"))?;
        a.last += 1;
        let (to, over) = mpsc::channel();
        a.waits.insert(a.last, to);
        line.json(&json!({ "t": "do", "id": a.last, "file": f, "command": name, "tab": t, "text": text }));
        Ok(over)
    })
}

/// What the user says in carTerm's window or on the page, which have their own words for why
/// something is not done; `answer`: to whoever asked. Not for
/// programs: what they write runs only when its user has allowed it.
pub fn ui(v: &Value, answer: impl FnOnce(Value) + Send + 'static) {
    let file = v["file"].as_str().unwrap_or("").to_string();
    look();
    // `of`: that version alone.
    let says = |of: Option<&str>, f: &dyn Fn(&mut Script)| {
        let changed = with(|a| {
            let before = a.kept.clone();
            if let Some(k) = a.kept.get_mut(&file).filter(|k| !k.gone && of.is_none_or(|h| h == k.hash)) {
                f(k);
                k.said += 1;
            }
            keep(a, &before)
        });
        if changed {
            mesh::changed();
        }
        serves();
    };
    match v["do"].as_str() {
        Some("allow") => says(v["hash"].as_str(), &|k| (k.allowed, k.off) = (true, false)),
        Some("off") => says(None, &|k| k.off = v["off"] == true),
        Some("text") => {
            let t = with(|a| a.texts.get(&file).cloned());
            answer(json!({ "t": "script", "do": "text", "file": file, "hash": t.as_deref().map(hash), "text": t }));
        }
        // By its user's own hand, so it is allowed with that.
        Some("save") if is_name(&file) => {
            let text = v["text"].as_str().unwrap_or("");
            let is = with(|a| a.kept.get(&file).filter(|k| !k.gone).map(|k| k.hash.clone()));
            let why = match () {
                _ if text.len() as u64 > LARGE => Some("large".into()),
                _ if is.is_some() && !v["hash"].is_string() => Some("taken".into()),
                _ if is.as_deref() != v["hash"].as_str() => Some("changed".into()),
                _ => fs::create_dir_all(folder()).and_then(|()| own::write(&folder().join(&file), text)).err().map(|e| e.to_string()),
            };
            if why.is_none() {
                look();
                says(Some(&hash(text)), &|k| (k.allowed, k.off) = (true, false));
            }
            answer(json!({ "t": "script", "do": "saved", "file": file, "why": why }));
        }
        Some("save") => answer(json!({ "t": "script", "do": "saved", "file": file, "why": "name" })),
        Some("remove") if is_name(&file) => {
            let _ = fs::remove_file(folder().join(&file));
            look();
        }
        Some("run") => {
            let (name, v) = (v["command"].as_str().unwrap_or("").to_string(), v.clone());
            // carTerm is asked about the tab, on the line that this came on.
            thread::spawn(move || {
                let why = match command(&file, &name, &v["tab"], &v["text"]) { Ok(over) => over.recv().unwrap_or(None), Err(n) => Some(crate::cli::why(&n)) };
                if let Some(why) = why {
                    let _ = api::notify(&By::default(), &json!({ "script": name, "text": why }));
                }
            });
        }
        Some("log") => answer(json!({ "t": "script", "do": "log", "list": with(|a| a.log.iter().map(|l| json!({ "at": l.1, "file": l.2, "text": l.3 })).collect::<Vec<_>>()) })),
        _ => {}
    }
}

// The others of the network.

pub fn mark() -> Value {
    with(|a| if a.begun { json!(a.kept) } else { Value::Null })
}
/// What another one has: what is newer there is asked for.
pub fn theirs(id: &str, v: &Value) {
    let Ok(all) = serde_json::from_value::<BTreeMap<String, Script>>(v.clone()) else { return };
    // It is here, or gone everywhere.
    let has = |a: &All, n: &str, k: &Script| k.gone || a.texts.get(n).is_some_and(|t| hash(t) == k.hash);
    let same = with(|a| !a.begun || all.iter().all(|(n, t)| a.kept.get(n).is_some_and(|k| k.rank() >= t.rank() && (k.version() != t.version() || a.texts.contains_key(n) || k.gone))));
    if same {
        return;
    }
    // What was changed here meanwhile counts as well.
    look();
    let (changed, wants) = with(|a| {
        let (before, mut wants) = (a.kept.clone(), vec![]);
        for (n, t) in all.into_iter().filter(|(n, _)| is_name(n)) {
            let k = a.kept.get(&n).cloned().unwrap_or_default();
            if t.rank() <= k.rank() && (t.version() != k.version() || has(a, &n, &k)) {
                continue;
            }
            match () {
                // It comes with the file.
                _ if !has(a, &n, &t) => wants.push(n),
                _ => {
                    if t.gone {
                        aside(&n);
                    }
                    a.kept.insert(n, t);
                }
            }
        }
        (keep(a, &before), wants)
    });
    wants.iter().for_each(|n| _ = mesh::send(id, &json!({ "t": "script", "want": n })));
    if changed {
        look();
        mesh::changed();
    }
}
/// What was here before another one took its place: that may have been somebody's work.
fn aside(name: &str) {
    let (f, old) = (folder().join(name), folder().join("old"));
    if f.exists() {
        let _ = fs::create_dir_all(&old).and_then(|()| fs::rename(f, old.join(name)));
    }
}
/// One of them wants a file, or gives one.
pub fn comes(id: &str, v: &Value) {
    if let Some(n) = v["want"].as_str() {
        let Some((text, of)) = with(|a| Some((a.texts.get(n)?.clone(), a.kept.get(n)?.clone()))) else { return };
        mesh::send(id, &json!({ "t": "script", "give": n, "text": text, "of": of }));
    }
    let (Some(n), Some(text), Ok(of)) = (v["give"].as_str(), v["text"].as_str(), serde_json::from_value::<Script>(v["of"].clone())) else { return };
    if !is_name(n) || hash(text) != of.hash || of.gone {
        return;
    }
    look();
    let wrote = with(|a| {
        let (before, had) = (a.kept.clone(), a.kept.get(n).cloned().unwrap_or_default());
        let is_lost = of.version() == had.version() && !a.texts.contains_key(n);
        if of.rank() <= had.rank() && !is_lost {
            return false;
        }
        if had.hash != of.hash {
            aside(n);
        }
        if let Err(e) = fs::create_dir_all(folder()).and_then(|()| own::write(&folder().join(n), text)) {
            crate::log(&format!("scripts: {n}: {e}"), true);
            return false;
        }
        if of.rank() > had.rank() {
            a.kept.insert(n.into(), of);
        }
        keep(a, &before);
        true
    });
    if wrote {
        look();
        mesh::changed();
    }
}

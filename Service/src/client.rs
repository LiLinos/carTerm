//! Whoever asks the services (technical-design.md §24): `carterm`, its MCP server, a script. A
//! connection to the one of this machine, which may lead on to another one of the network.
use crate::api::{By, No, Said, known, no};
use crate::os::{self, UnixStream};
use crate::procs::{self, Process};
use crate::term::Line;
use crate::wire::{Frame, Incoming};
use crate::{shell, sys};
use serde_json::{Value, json};
use std::io::{self, Read, Write};
use std::path::PathBuf;
use std::cell::RefCell;
use std::sync::{Arc, Mutex, Weak};
use std::{env, thread};

pub struct Client {
    pub line: Arc<Line>,
    from: Incoming,
    pub by: By,
    last: u64,
}

/// Who runs this program: an agent, if one of those that have started it is one; the user, if it
/// has a terminal; and else something that nobody watches, which is asked about as an agent is.
pub fn who() -> By {
    let tab = ["CARTERM_TAB_ID", "LC_CARTERM_SESSION"].iter().find_map(|k| env::var(k).ok()).filter(|t| t.len() == 36);
    let (mut p, mut above) = (std::process::id() as i32, vec![]);
    for _ in 0..24 {
        let Some(q) = os::parent(p).filter(|q| *q > 1) else { break };
        above.extend(Process::find(q));
        p = q;
    }
    // What runs the tests may itself be one.
    #[cfg(debug_assertions)]
    if let Ok(w) = env::var("CARTERM_TEST_WHO") {
        return By { key: w.clone(), name: w.clone(), who: w, tab, ..By::default() };
    }
    let of = |who: &str, name: String, pid: i32| By { who: who.into(), key: format!("{name}-{pid}-{}", os::hostname()), name, tab: tab.clone(), ..By::default() };
    // The service itself, for its user's click.
    if above.first().is_some_and(|p| p.name.starts_with("carterm-service") && p.args.get(1).is_none_or(|a| a == "--resume")) {
        return of("person", String::new(), 0);
    }
    if let Some(s) = above.iter().find(|p| p.args.get(1).is_some_and(|a| a == "scripts") && p.args.first().is_some_and(|a| a.contains("carterm"))) {
        return of("script", s.args.get(2).cloned().unwrap_or_default(), s.pid);
    }
    if let Some(a) = above.iter().find(|p| p.is_agent()) {
        return of("agent", a.called(), a.pid);
    }
    if os::has_terminal() {
        return of("person", String::new(), 0);
    }
    let first = above.iter().find(|p| !procs::is_shell(&p.name)).or(above.first());
    of("agent", first.map_or(String::new(), |p| p.name.clone()), first.map_or(0, |p| p.pid))
}

/// The sockets that there may be: that of the terminal this runs in, and the usual one.
fn places() -> Vec<PathBuf> {
    // Before 0.23 it was one of carTerm's own, which speaks otherwise.
    let own = env::var("CARTERM_AGENT_SOCKET").ok().map(PathBuf::from).filter(|p| !p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("agent-")));
    let usual = if cfg!(target_os = "macos") { os::ours().join("service") } else { shell::folder().join("service") };
    own.into_iter().chain([usual]).collect()
}

/// It was started in a tab of carTerm. Some agents pass on only what their settings name, which
/// was the socket alone before 0.23.
pub fn is_inside(by: &By) -> bool {
    by.tab.is_some() || env::var_os("CARTERM_AGENT_SOCKET").is_some()
}

type Lines = Arc<Mutex<Vec<Weak<Line>>>>;
thread_local! {
    static WATCHED: RefCell<Option<Lines>> = const { RefCell::new(None) };
}
/// Every connection that this thread makes from now on goes in there, for somebody else to end.
pub fn watched(l: &Lines) {
    WATCHED.set(Some(l.clone()));
}

impl Client {
    pub fn here(by: &By) -> Result<Client, No> {
        // As its tools always were (§14.1).
        if by.who == "agent" && !is_inside(by) {
            return Err(no("outside"));
        }
        let none = |e: io::Error| No("none", e.to_string());
        let (s, from) = match places().iter().find_map(|p| UnixStream::connect(p).ok()) {
            Some(s) => {
                let mut from = Incoming::new(s.try_clone().map_err(none)?);
                if !shell::next(&mut from).is_some_and(|v| v.0["t"] == "hello") {
                    return Err(no("desk"));
                }
                (s, from)
            }
            // On a Mac carTerm starts it.
            None if cfg!(target_os = "macos") => return Err(no("desk")),
            None => shell::service(true).map(|(s, from, _)| (s, from)).map_err(none)?,
        };
        let line = Line::new(s);
        WATCHED.with_borrow(|w| if let Some(w) = w { w.lock().unwrap().push(Arc::downgrade(&line)) });
        Ok(Client { from, line, by: by.clone(), last: 0 })
    }
    /// The next word, whatever it is.
    pub fn heard(&mut self) -> Option<Value> {
        loop {
            if let Frame::Json(j) = self.from.frame()? {
                return Some(serde_json::from_slice(&j).unwrap_or_default());
            }
        }
    }
    /// From now on this is a connection to that service.
    pub fn through(mut self, service: &str) -> Result<Client, No> {
        self.line.json(&json!({ "t": "through", "to": service }));
        match self.heard() {
            Some(v) if v["t"] == "done" => {}
            _ => return Err(no("away")),
        }
        // It greets as well.
        self.heard().filter(|v| v["t"] == "hello").ok_or(no("away"))?;
        Ok(self)
    }
    pub fn ask(&mut self, verb: &str, a: Value) -> Said {
        self.asks(verb, a);
        loop {
            let v = self.heard().ok_or(no("quit"))?;
            if v["n"] == self.last || v["t"] == "failed" && v["n"].is_null() {
                return said(&v);
            }
        }
    }
    /// Without waiting for the answer.
    pub fn asks(&mut self, verb: &str, mut a: Value) {
        self.last += 1;
        if !a.is_object() {
            a = json!({});
        }
        (a["t"], a["n"], a["verb"], a["by"]) = ("api".into(), self.last.into(), verb.into(), json!(self.by));
        self.line.json(&a);
    }
}
fn said(v: &Value) -> Said {
    if v["t"] == "said" {
        return Ok(v["v"].clone());
    }
    // One of before says that in words of its own.
    match v["n"].is_null() {
        true => Err(no("old")),
        false => Err(No(known(v["why"].as_str().unwrap_or("")), v["more"].as_str().unwrap_or("").into())),
    }
}

/// The one program that changes a file now, of all that are at this service.
pub struct Alone(Option<Client>, Value);
pub fn alone(by: &By, machine: &str, path: &str) -> Alone {
    let mut a = Alone(Client::here(by).ok(), json!({ "machine": machine, "path": path }));
    a.says("hold");
    a
}
impl Alone {
    fn says(&mut self, what: &str) -> u64 {
        let mut a = self.1.clone();
        a["do"] = what.into();
        self.0.as_mut().and_then(|c| c.ask("file", a).ok()).and_then(|v| v["writes"].as_u64()).unwrap_or(0)
    }
    pub fn wrote(mut self) {
        self.says("wrote");
    }
}
/// How often it was written so far, as far as it matters: another number, another file.
pub fn writes(c: &mut Client, machine: &str, path: &str) -> u64 {
    c.ask("file", json!({ "machine": machine, "path": path })).ok().and_then(|v| v["writes"].as_u64()).unwrap_or(0)
}

/// A tab, and a connection to the service that has it.
pub struct Found {
    pub client: Client,
    pub id: String,
}
/// By the beginning of its id, by its name or a part of that; none: the one that this runs in.
/// Of the services that are there; the one of this machine counts first.
pub fn tab(by: &By, what: Option<&str>) -> Result<Found, No> {
    let mut c = Client::here(by)?;
    let mut all: Vec<(Option<String>, String, String)> = vec![];
    let of = |r: &Value, k: &str| r[k].as_str().unwrap_or("").to_string();
    match c.ask("tabs", Value::Null) {
        Ok(l) => all.extend(l.as_array().into_iter().flatten().map(|r| (None, of(r, "id"), of(r, "name")))),
        Err(No("desk", _)) => {}
        Err(e) => return Err(e),
    }
    let s = c.ask("state", Value::Null)?;
    for o in s["services"].as_array().into_iter().flatten().filter(|o| o["here"] == true) {
        for t in o["tabs"].as_array().into_iter().flatten().filter(|t| !all.iter().any(|a| a.1.eq_ignore_ascii_case(t["id"].as_str().unwrap_or("")))).collect::<Vec<_>>() {
            let (place, title) = (t["host"].as_str().map_or_else(|| of(o, "name"), String::from), of(t, "title"));
            all.push((Some(of(o, "id")), of(t, "id"), if title.is_empty() || title == place { place } else { format!("{place} · {title}") }));
        }
    }
    let found = match what {
        None => {
            let own = by.tab.as_ref().ok_or(no("tab"))?;
            all.iter().filter(|a| a.1.eq_ignore_ascii_case(own)).collect::<Vec<_>>()
        }
        Some(w) => {
            let l = w.trim().to_lowercase();
            let is_id = l.len() >= 4 && l.chars().all(|c| c.is_ascii_hexdigit() || c == '-');
            let steps: [&dyn Fn(&&(Option<String>, String, String)) -> bool; 4] = [&|a| is_id && a.1.to_lowercase().starts_with(&l), &|a| a.2.to_lowercase() == l, &|a| a.2.to_lowercase().split(" · ").any(|p| p == l), &|a| a.2.to_lowercase().contains(&l)];
            steps.iter().map(|f| all.iter().filter(f).collect::<Vec<_>>()).find(|f| !f.is_empty()).unwrap_or_default()
        }
    };
    match found[..] {
        [] => Err(No("tab", what.unwrap_or("").into())),
        [(to, id, _)] => {
            let client = match to { Some(s) => c.through(s)?, None => c };
            Ok(Found { client, id: id.clone() })
        }
        _ => Err(No("many", found.iter().map(|f| format!("{}  {}", &f.1[..8.min(f.1.len())], f.2)).collect::<Vec<_>>().join("\n"))),
    }
}

/// `carterm-service via <service> exec <line>` or `via <service> files`: what runs on the machine of
/// another service, as if it ran here (`afar::here`).
pub fn via(service: &str, words: &[&str]) -> io::Result<i32> {
    let other = |e: No| io::Error::new(io::ErrorKind::NotConnected, if e.0 == "away" { "that service is not there".into() } else { format!("{} {}", e.0, e.1) });
    let mut c = Client::here(&By { who: "person".into(), ..By::default() }).and_then(|c| c.through(service)).map_err(other)?;
    c.line.json(&json!({ "t": "run", "words": words }));
    let l = c.line.clone();
    thread::spawn(move || {
        let (mut b, mut i) = (vec![0; 64 << 10], io::stdin().lock());
        loop {
            let n = i.read(&mut b).unwrap_or(0);
            if !l.bytes(&b[..n]) || n == 0 {
                break;
            }
        }
    });
    let mut out = os::out()?;
    while let Some(f) = c.from.frame() {
        match f {
            Frame::Bytes(b) => out.write_all(&b)?,
            Frame::Json(j) => {
                let v: Value = serde_json::from_slice(&j).unwrap_or_default();
                match v["t"].as_str() {
                    Some("failed") => io::stderr().write_all(v["why"].as_str().unwrap_or("").as_bytes())?,
                    Some("exit") => return Ok(v["status"].as_i64().unwrap_or(255) as i32),
                    _ => {}
                }
            }
            Frame::Web(_) => {}
        }
    }
    Ok(255)
}

/// For whoever has one at a time open and may be stopped: what comes on a line, elsewhere.
pub fn listen(c: Client, mut f: impl FnMut(Value) + Send + 'static) -> Arc<Line> {
    let (line, mut from) = (c.line.clone(), c.from);
    thread::spawn(move || {
        while let Some(x) = from.frame() {
            if let Frame::Json(j) = x {
                f(serde_json::from_slice(&j).unwrap_or_default());
            }
        }
        f(Value::Null);
    });
    line
}

/// A new name for a program that reads for itself.
pub fn key(name: &str) -> String {
    format!("{name}-{}", sys::uuid())
}

//! What a program asks of this service (technical-design.md §24): `carterm`, its MCP server, a
//! script. It only answers questions about tabs, machines and who may do what; commands and files
//! are the asking program's own work (`remote.rs`). One question, one answer, which has the number
//! of the question; several may be under way on a line.
//! On a Mac carTerm itself knows the windows: what the tabs are, and opens, closes and chooses
//! them, is asked of it on a line that it keeps here (`desk`).
use crate::away::{Kit, Tab};
use crate::consent::{self, Answer, Question};
use crate::core::Core;
use crate::input::Key;
use crate::link::link;
use crate::procs::{self, Process};
use crate::tailscale::home;
use crate::status::{BLOCKED, DONE, ERROR, WORKING};
use crate::term::{Line, Term};
use crate::{ALL, PLACE, away, events, mesh, os, own, setup, web, works};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::process::Command;
use std::sync::atomic::AtomicUsize;
use std::sync::{Arc, Condvar, Mutex, Weak, mpsc};
use std::thread;
use std::time::{Duration, Instant};

/// Lines that are only for this: they keep no service from being updated.
pub static LINES: AtomicUsize = AtomicUsize::new(0);
/// Nothing printed for so long: a program waits for something.
pub const QUIET: f64 = 3.0;

/// Who asks, as it says itself: the rules are against mistakes, not against the user's own programs.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct By {
    /// person, agent, script.
    pub who: String,
    /// `claude`, `pi`; of a script, its file.
    pub name: String,
    /// Each that reads for itself has one: what it has read counts for nobody else.
    pub key: String,
    /// The tab that it runs in, and what that is called.
    pub tab: Option<String>,
    pub tab_name: String,
    /// It asks its user itself before each time that it types.
    pub asks: bool,
}
impl By {
    fn is_person(&self) -> bool {
        self.who == "person"
    }
    fn is_agent(&self) -> bool {
        !self.is_person() && self.who != "script"
    }
}

/// Why not: a word that whoever asked puts into its user's language, and what goes with it.
#[derive(Clone, Debug, PartialEq)]
pub struct No(pub &'static str, pub String);
pub type Said = Result<Value, No>;
pub fn no(why: &'static str) -> No {
    No(why, String::new())
}

/// A tab as a program is told of it (`carterm tabs --json`).
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Row {
    #[serde(serialize_with = "small")]
    pub id: String,
    /// What a program calls it by: machine and title, with a number where two would be the same.
    pub name: String,
    pub machine: String,
    pub title: String,
    /// The machine that it is logged in to; none: that of its service.
    pub host: Option<String>,
    pub folder: Option<String>,
    /// What is in front, and its whole line.
    pub program: Option<String>,
    pub command: Option<String>,
    /// At the prompt of its shell; not known: none.
    pub at_prompt: Option<bool>,
    /// working, waiting, done, error: as its program says; ended, lost; attention: it has rung;
    /// connecting: its ssh logs in, and may ask for a password; transfer: a file goes through it.
    pub state: Option<String>,
    pub message: Option<String>,
    /// Seconds since it printed something.
    pub idle: Option<f64>,
    /// Seconds since something was typed there by this interface.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub typed: Option<f64>,
    pub full_screen: bool,
    /// A machine that is tagged red, or an ssh to one: agents and scripts only look.
    pub read_only: bool,
    /// On a Mac: which window, and whether it is the one in front there; of tmux, which pane.
    pub window: Option<u32>,
    pub active: bool,
    pub pane: Option<i64>,
    pub panes: Option<u32>,
    /// Opened on a page; in no window of the Mac.
    pub elsewhere: bool,
    /// A shell is in front, which may be one that runs a line (`sh -c`).
    #[serde(skip_serializing)]
    pub runs_by_shell: bool,
}

/// One way to write it, whoever made it.
fn small<S: serde::Serializer>(id: &str, s: S) -> Result<S::Ok, S::Error> {
    s.serialize_str(&id.to_lowercase())
}

struct Seen {
    program: Option<String>,
    full: bool,
    pane: Option<i64>,
    /// The screen, when nothing had been printed for a while: a question, a prompt.
    waiting: Option<String>,
    at: Instant,
}
#[derive(Default)]
struct Memory {
    seen: BTreeMap<(String, String), Seen>,
    /// Who has opened a tab may close it.
    opened: BTreeMap<String, String>,
    typed: BTreeMap<String, Instant>,
    /// Machines, and jobs, that are allowed until the service ends.
    machines: BTreeSet<String>,
    jobs: BTreeSet<String>,
}
static MEMORY: Mutex<Memory> = Mutex::new(Memory { seen: BTreeMap::new(), opened: BTreeMap::new(), typed: BTreeMap::new(), machines: BTreeSet::new(), jobs: BTreeSet::new() });

// carTerm's line.

struct Desk {
    line: Arc<Line>,
    asked: BTreeMap<u64, mpsc::Sender<Value>>,
    last: u64,
}
static DESK: Mutex<Option<Desk>> = Mutex::new(None);
/// What carTerm has last said of itself: `off`, which machines need a word (`confirm`), `version`.
static SAID: Mutex<Value> = Mutex::new(Value::Null);

/// carTerm is here; or has something new to say of itself.
pub fn desk(line: &Arc<Line>, said: Value) {
    #[cfg(unix)]
    before(&said);
    *SAID.lock().unwrap() = said;
    let mut d = DESK.lock().unwrap();
    if d.as_ref().is_some_and(|d| Arc::ptr_eq(&d.line, line)) {
        return;
    }
    *d = Some(Desk { line: line.clone(), asked: BTreeMap::new(), last: 0 });
    drop(d);
    line.json(&json!({ "t": "asks", "list": consent::all() }));
    line.json(&json!({ "t": "works", "list": works::list() }));
    line.json(&crate::scripts::desk());
    mesh::changed();
}
/// Up to 0.22 carTerm had a socket of its own for these programs. Those that were started then
/// still ask there; they are told what to do, as long as this runs.
#[cfg(unix)]
fn before(said: &Value) {
    use std::io::{BufRead, BufReader, Write};
    static THERE: Mutex<BTreeSet<String>> = Mutex::new(BTreeSet::new());
    for p in said["before"].as_array().into_iter().flatten().filter_map(Value::as_str) {
        if !THERE.lock().unwrap().insert(p.into()) {
            continue;
        }
        let _ = std::fs::remove_file(p);
        let Ok(l) = os::UnixListener::bind(p) else { continue };
        thread::spawn(move || {
            for mut s in l.incoming().flatten() {
                thread::spawn(move || {
                    let _ = s.set_read_timeout(Some(Duration::from_secs(5)));
                    let _ = BufReader::new(&s).read_line(&mut String::new());
                    let _ = s.write_all(b"{\"ok\":false,\"text\":\"carTerm was updated, and this MCP server is still the one from before. The user has to connect it again: in Claude Code with /mcp (carterm, Reconnect), elsewhere by starting the agent again.\"}\n");
                });
            }
        });
    }
}
/// That line has ended.
pub fn over(line: &Arc<Line>) {
    line.ends();
    works::over(line);
    let mut d = DESK.lock().unwrap();
    if d.as_ref().is_some_and(|d| Arc::ptr_eq(&d.line, line)) {
        *d = None;
        drop(d);
        mesh::changed();
    }
}
pub fn has_desk() -> bool {
    DESK.lock().unwrap().is_some()
}
pub fn to_desk(v: Value) {
    let line = DESK.lock().unwrap().as_ref().map(|d| d.line.clone());
    if let Some(l) = line {
        l.json(&v);
    }
}
pub fn answered(n: u64, v: Value) {
    let to = DESK.lock().unwrap().as_mut().and_then(|d| d.asked.remove(&n));
    if let Some(t) = to {
        let _ = t.send(v);
    }
}
fn call(verb: &str, a: Value, within: Duration) -> Said {
    let heard = {
        let mut d = DESK.lock().unwrap();
        let d = d.as_mut().ok_or(no("desk"))?;
        let (to, heard) = mpsc::channel();
        d.last += 1;
        d.asked.insert(d.last, to);
        let (line, n) = (d.line.clone(), d.last);
        line.json(&json!({ "t": "call", "n": n, "verb": verb, "a": a }));
        heard
    };
    let v = heard.recv_timeout(within).map_err(|_| no("desk"))?;
    match v["why"].as_str() {
        Some(w) => Err(No(known(w), v["more"].as_str().unwrap_or("").into())),
        None => Ok(v["v"].clone()),
    }
}
const SOON: Duration = Duration::from_secs(20);
/// The reasons there are.
pub fn known(w: &str) -> &'static str {
    const ALL: [&str; 31] = ["outside", "files", "kept", "service", "away", "quit", "many", "desk", "tab", "host", "declined", "nobody", "red", "changed", "front", "unread", "ended", "own", "connect", "busy", "secret", "text", "key", "start", "off", "file", "folder", "none", "window", "script", "old"];
    ALL.iter().find(|k| **k == w).copied().unwrap_or("none")
}

/// `carterm` of this very service, for what it has done by it.
pub fn command(words: &[&str]) -> Command {
    let mut c = Command::new(crate::own::program());
    c.arg("cli").args(words).envs(PLACE.get().map(|p| ("CARTERM_AGENT_SOCKET", p)));
    c
}

// The environment of every terminal.

/// What programs in a terminal need to find this service and to know which one they are in. The
/// names are those that the programs' own settings pass on (§14.1).
pub fn environment(tab: &str, env: &mut BTreeMap<String, String>) {
    let Some(p) = PLACE.get() else { return };
    if SAID.lock().unwrap()["off"] == true {
        return;
    }
    let mut put = |k: &str, v: String| _ = env.entry(k.into()).or_insert(v);
    put("CARTERM_AGENT_SOCKET", p.to_string_lossy().into_owned());
    put("CARTERM_AGENT_TOKEN", "carterm".into());
    put("CARTERM_TAB_ID", tab.to_lowercase());
}

// Questions.

/// One of them, answered on a thread of its own.
pub fn asked(line: &Arc<Line>, mut a: Map<String, Value>) {
    let line = line.clone();
    thread::spawn(move || {
        let n = a.remove("n").unwrap_or_default();
        let verb = a.remove("verb").unwrap_or_default();
        let by: By = a.remove("by").and_then(|b| serde_json::from_value(b).ok()).unwrap_or_default();
        let r = does(verb.as_str().unwrap_or(""), &by, &Value::Object(a), &line);
        let mut v = match r {
            Ok(v) => json!({ "t": "said", "v": v }),
            Err(No(why, more)) => json!({ "t": "failed", "why": why, "more": more }),
        };
        v["n"] = n;
        line.json(&v);
    });
}

fn text<'a>(a: &'a Value, k: &str) -> &'a str {
    a[k].as_str().unwrap_or("")
}

pub fn does(verb: &str, by: &By, a: &Value, line: &Arc<Line>) -> Said {
    if by.is_agent() && SAID.lock().unwrap()["off"] == true {
        return Err(no("off"));
    }
    web::web().away.is_here();
    match verb {
        "state" => Ok(state()),
        "tabs" => Ok(json!(rows(a["deep"] == true, None)?)),
        "tab" => Ok(json!(row(text(a, "tab"), a["deep"] == true)?)),
        "look" => look(by, a),
        "type" => types(by, a, line),
        "open" => open(by, a, line),
        "close" => close(by, a, line),
        "rename" => {
            let (r, name) = (row(text(a, "tab"), false)?, text(a, "name"));
            let ours = || web::web().away.names(&r.id, name);
            if has_desk() { call("rename", json!({ "tab": r.id, "name": name }), SOON)?; } else if ours() { web::web().tabs_changed() } else { return Err(no("tab")) }
            Ok(Value::Null)
        }
        "select" => {
            let r = row(text(a, "tab"), false)?;
            if r.elsewhere { Err(no("window")) } else { call("select", json!({ "tab": r.id }), SOON) }
        }
        "status" => status(by, a),
        "notify" => notify(by, a),
        "ask" => {
            let options: Vec<String> = a["options"].as_array().into_iter().flatten().filter_map(Value::as_str).map(String::from).collect();
            match consent::ask(Question { kind: "ask".into(), title: text(a, "title").into(), options, ..of(by) }, line) {
                Answer::Is(n) => Ok(json!({ "n": n })),
                Answer::No => Err(no("declined")),
                Answer::Nobody => Err(no("nobody")),
            }
        }
        "hosts" => hosts(),
        "way" => way(text(a, "host"), a["files"] == true),
        "allow" => allow(by, a, line),
        // Those of scripts come by the clock, and would push all others off the list.
        "work" if by.who == "script" => Ok(json!({})),
        "work" => {
            let mut w: works::Work = serde_json::from_value(a["work"].clone()).unwrap_or_default();
            (w.by, w.tab) = (by.name.clone(), by.tab.clone());
            Ok(json!({ "id": works::begins(w, line) }))
        }
        "worked" => {
            works::says(text(a, "id"), a);
            Ok(Value::Null)
        }
        "works" => Ok(works::list()),
        "stop" => Ok(json!(works::stop(text(a, "id")))),
        "file" => Ok(json!({ "writes": file(a, line) })),
        "show" => call("show", a.clone(), Duration::from_secs(120)),
        "watch" => {
            let which: Vec<String> = a["events"].as_array().into_iter().flatten().filter_map(Value::as_str).map(String::from).collect();
            events::watch(line, if which.is_empty() { events::ALL_OF_THEM.map(String::from).into() } else { which });
            Ok(Value::Null)
        }
        "scripts" | "script" => crate::scripts::does(verb, by, a, line),
        _ => Err(no("old")),
    }
}

/// Which service this is, and what the others of its network keep.
fn state() -> Value {
    let who = link().who().or_else(|| web::web().away.kit().map(|k| (own::id_here(), k.mac)));
    let (id, name) = who.unwrap_or_else(|| (String::new(), os::hostname()));
    let said = SAID.lock().unwrap().clone();
    let version = said["version"].as_str().map_or_else(setup::version, String::from);
    let known = mesh::known();
    let others: Vec<Value> = link().members().iter().filter(|m| m.service && m.id != id && !m.id.is_empty()).map(|m| {
        let k = &known[&m.id];
        json!({ "id": m.id, "name": m.name, "here": k["here"] == true, "version": k["version"], "desk": k["desk"] == true, "tabs": k["tabs"] })
    }).collect();
    json!({ "id": id, "name": name, "system": std::env::consts::OS, "version": version, "desk": has_desk(), "services": others })
}

// Tabs.

/// What this service calls its own machine.
fn here() -> String {
    web::web().away.kit().map(|k| k.mac).filter(|n| !n.is_empty()).or_else(|| link().who().map(|w| w.1)).unwrap_or_else(os::hostname)
}
fn term(id: &str) -> Option<Arc<Term>> {
    ALL.get().and_then(|a| a.term(id).or_else(|| a.term(&id.to_lowercase())).or_else(|| a.term(&id.to_uppercase())))
}

/// `deep`: machines are asked what runs in front there, `Some` tab's alone.
fn rows(deep: bool, only: Option<&str>) -> Result<Vec<Row>, No> {
    let mut all: Vec<Row> = if has_desk() {
        serde_json::from_value(call("tabs", json!({ "deep": deep, "only": only }), SOON)?).map_err(|e| No("none", e.to_string()))?
    } else {
        let k = web::web().away.now().ok_or(no("desk"))?;
        // Those on other machines are asked there, all at once.
        thread::scope(|s| {
            let asked: Vec<_> = k.tabs.iter().map(|t| s.spawn(|| ours(&k, t, deep))).collect();
            asked.into_iter().filter_map(|h| h.join().ok().flatten()).collect()
        })
    };
    all.iter_mut().for_each(Row::fill);
    let names: Vec<String> = all.iter().map(|r| if r.title.is_empty() || r.title == r.machine { r.machine.clone() } else { format!("{} · {}", r.machine, r.title) }).collect();
    for (i, r) in all.iter_mut().enumerate() {
        r.name.clone_from(&names[i]);
        if names.iter().filter(|n| **n == names[i]).count() > 1 {
            r.name += &format!(" #{}", names[..=i].iter().filter(|n| **n == names[i]).count());
        }
    }
    Ok(all)
}
impl Row {
    /// What its terminal says, wherever the rest is from.
    fn fill(&mut self) {
        self.title = away::plain(&self.title);
        self.typed = MEMORY.lock().unwrap().typed.get(&self.id.to_lowercase()).map(|t| t.elapsed().as_secs_f64());
        let Some(t) = term(&self.id) else { return };
        let mut n = t.now.lock().unwrap();
        self.full_screen = n.core.other_screen();
        self.idle = n.printed.map(|p| p.elapsed().as_secs_f64());
        if n.ended.is_some() {
            return;
        }
        let (at_prompt, news) = (n.core.at_prompt(), n.core.news());
        // By the shell's own marks, where it makes them: sure, and for nothing.
        if let Some((c, _)) = &news.runs && self.command.as_ref().is_none_or(|_| self.runs_by_shell) {
            self.at_prompt = Some(false);
            self.command = Some(c.clone()).filter(|c| !c.is_empty()).or(self.command.take());
        }
        if self.at_prompt.is_none() && (at_prompt || news.runs.is_some() || !news.ran.is_empty()) {
            self.at_prompt = Some(at_prompt);
        }
        if let Some(r) = news.board.top() {
            self.state = match r.state { BLOCKED => Some("waiting"), ERROR => Some("error"), DONE => Some("done"), WORKING => Some("working"), _ => None }.map(String::from);
            self.message = r.says.clone();
        }
    }
}
fn ours(k: &Kit, t: &Tab, deep: bool) -> Option<Row> {
    let (w, x) = (k.now(t)?, t.term()?);
    let of = |n: &str| w.get(n).and_then(Value::as_str).map(String::from);
    let mut r = Row { id: t.id.clone(), machine: t.host.clone().unwrap_or_else(|| k.mac.clone()), host: t.host.clone(), title: of("title").unwrap_or_default(), elsewhere: true, ..Row::default() };
    r.read_only = w.get("readOnly").is_some_and(|v| v == true);
    if w.contains_key("broken") {
        r.state = Some("lost".into());
        return Some(r);
    }
    if of("state").as_deref() == Some("attention") {
        r.state = Some("attention".into());
    }
    let front = match (&t.host, x.front()) {
        (None, Some(f)) => f.said().and_then(|(s, _)| procs::there(s.as_bytes())),
        (Some(_), _) if deep => web::web().away.front_there(t),
        _ => None,
    };
    if let Some((folder, p)) = front {
        r.stands(folder, &p);
    }
    Some(r)
}
impl Row {
    fn stands(&mut self, folder: String, p: &Process) {
        self.folder = Some(folder);
        self.runs_by_shell = procs::is_shell(&p.name) && p.name != "tmux";
        self.at_prompt = Some(self.runs_by_shell && !p.args.iter().any(|a| a == "-c"));
        let line = if p.args.is_empty() { p.name.clone() } else { p.args.join(" ") };
        self.command = Some(line.chars().map(|c| if c.is_control() { ' ' } else { c }).take(200).collect());
        self.program = Some(p.effective()).filter(|n| !n.is_empty());
    }
}

/// By its whole id.
pub fn row(id: &str, deep: bool) -> Result<Row, No> {
    if deep && !has_desk() {
        // Only that one is asked what runs there.
        let k = web::web().away.now().ok_or(no("desk"))?;
        let t = k.tabs.iter().find(|t| t.id.eq_ignore_ascii_case(id)).ok_or(no("tab"))?;
        let it = ours(&k, t, true).ok_or(no("tab"))?;
        let mut r = rows(false, None)?.into_iter().find(|r| r.id.eq_ignore_ascii_case(id)).ok_or(no("tab"))?;
        (r.folder, r.program, r.command, r.at_prompt, r.runs_by_shell) = (it.folder, it.program, it.command, it.at_prompt.or(r.at_prompt), it.runs_by_shell);
        r.fill();
        return Ok(r);
    }
    rows(deep, Some(id))?.into_iter().find(|r| r.id.eq_ignore_ascii_case(id)).ok_or(no("tab"))
}

/// For a page that has something for one of them (§24.7): the tabs with an agent in front that may
/// be typed in, and where `from` is, if it is ours.
pub fn agents(from: &str) -> Value {
    let all = rows(true, None).unwrap_or_default();
    let runs = |r: &&Row| {
        let args = r.command.as_deref().unwrap_or("").split(' ').map(String::from).collect();
        !r.read_only && Process { pid: 0, name: r.program.clone().unwrap_or_default(), args, place: None }.is_agent()
    };
    let list: Vec<Value> = all.iter().filter(runs).map(|r| json!({ "id": r.id.to_lowercase(), "name": r.name, "state": r.state })).collect();
    let from = all.iter().find(|r| r.id.eq_ignore_ascii_case(from)).map(|r| json!({ "machine": r.machine, "folder": r.folder }));
    json!({ "t": "agents", "list": list, "from": from })
}

/// The screen as it stands, for whoever wants to know whether it is still the same.
fn screen(r: &Row) -> String {
    let all = match term(&r.id) {
        Some(t) => t.now.lock().unwrap().core.screen(),
        None => call("text", json!({ "tab": r.id, "lines": 0 }), SOON).ok().and_then(|v| v["text"].as_str().map(String::from)).unwrap_or_default(),
    };
    all.lines().map(str::trim_end).collect::<Vec<_>>().join("\n").trim_matches('\n').into()
}
fn is_quiet(r: &Row) -> bool {
    r.idle.is_none_or(|q| q >= QUIET)
}

/// What a tab shows, which is what `by` has read of it from now on.
fn look(by: &By, a: &Value) -> Said {
    let r = row(text(a, "tab"), a["deep"] != false)?;
    let (lines, coloured) = (a["lines"].as_u64().unwrap_or(100) as usize, a["coloured"] == true);
    let shows = match term(&r.id) {
        Some(t) => {
            let n = t.now.lock().unwrap();
            if a["last"] == true { n.core.last(coloured).ok_or(no("none"))? } else if lines == 0 { n.core.screen() } else { n.core.shown(lines, coloured) }
        }
        None if a["last"] == true => return Err(no("none")),
        None => call("text", json!({ "tab": r.id, "lines": lines }), SOON)?["text"].as_str().unwrap_or("").into(),
    };
    let mut m = MEMORY.lock().unwrap();
    if m.seen.len() > 500 && let Some(k) = m.seen.iter().min_by_key(|s| s.1.at).map(|s| s.0.clone()) {
        m.seen.remove(&k);
    }
    drop(m);
    if !by.is_person() {
        let waiting = is_quiet(&r).then(|| screen(&r));
        MEMORY.lock().unwrap().seen.insert((by.key.clone(), r.id.to_lowercase()), Seen { program: r.program.clone(), full: r.full_screen, pane: r.pane, waiting, at: Instant::now() });
    }
    Ok(json!({ "text": shows, "tab": r }))
}

/// A question of this one, as the user sees who asks.
fn of(by: &By) -> Question {
    let name = by.tab.as_ref().and_then(|t| row(t, false).ok()).map(|r| r.name);
    Question { by: by.name.clone(), from: name.unwrap_or_else(|| by.tab_name.clone()), ..Question::default() }
}
fn asks(q: Question, line: &Line) -> Result<usize, No> {
    match consent::ask(q, line) {
        Answer::Is(n) => Ok(n),
        Answer::No => Err(no("declined")),
        Answer::Nobody => Err(no("nobody")),
    }
}

/// Whether `by` may type there now; the tab, as it is.
fn may_type(by: &By, id: &str) -> Result<Row, No> {
    let r = row(id, by.is_agent())?;
    if ["ended", "lost"].contains(&r.state.as_deref().unwrap_or("")) {
        return Err(no("ended"));
    }
    if by.is_person() {
        return Ok(r);
    }
    match r.state.as_deref() {
        Some("connecting") => return Err(no("secret")),
        Some("transfer") => return Err(No("none", "a file transfer (rz, sz) is running in this tab".into())),
        _ if r.read_only => return Err(no("red")),
        _ => {}
    }
    if term(&r.id).is_some_and(|t| t.pty.line() == crate::pty::Mode::Hidden) && r.host.is_none() {
        return Err(no("secret"));
    }
    if !by.is_agent() {
        return Ok(r);
    }
    if by.tab.as_ref().is_some_and(|t| t.eq_ignore_ascii_case(&r.id)) {
        return Err(no("own"));
    }
    let m = MEMORY.lock().unwrap();
    let was = m.seen.get(&(by.key.clone(), r.id.to_lowercase())).ok_or(no("unread"))?;
    if was.program != r.program || was.full != r.full_screen || was.pane != r.pane {
        return Err(No("front", format!("{} → {}", was.program.as_deref().unwrap_or("?"), r.program.as_deref().unwrap_or("?"))));
    }
    let waiting = was.waiting.clone();
    drop(m);
    // It waited for an answer then: what is typed must not answer something else.
    if waiting.is_some_and(|w| w != screen(&r)) {
        return Err(no("changed"));
    }
    Ok(r)
}

/// What an agent may type is what the user sees when asked: one line, with nothing that hides or
/// turns around what is seen.
pub fn problem(s: &str) -> Option<&'static str> {
    let bad = |c: char| matches!(c as u32, 0x202a..=0x202e | 0x2066..=0x2069 | 0x200e | 0x200f | 0x061c | 0x200b | 0x2060..=0x2064 | 0xfeff | 0xe0000..=0xe007f);
    match () {
        _ if s.chars().count() > 2000 => Some("longer than 2000 characters"),
        _ if s.contains(['\n', '\r', '\u{2028}', '\u{2029}', '\u{85}']) => Some("more than one line; press Return with the key enter"),
        _ if s.chars().any(char::is_control) => Some("control characters; use keys for special keys"),
        _ if s.chars().any(bad) => Some("characters that cannot be seen or change the order of others"),
        _ => None,
    }
}

/// As others write them too: `ctrl-c`, `C-c`, `^C`.
fn key(name: &str) -> String {
    let mut c = name.chars();
    let one = match (c.next(), c.next(), c.as_str()) {
        (Some('^'), Some(k), "") => format!("ctrl+{k}"),
        (Some(m @ ('C' | 'M' | 'S')), Some('-'), k) if !k.is_empty() => format!("{}+{k}", match m { 'C' => "ctrl", 'M' => "alt", _ => "shift" }),
        _ => name.into(),
    };
    ["ctrl", "alt", "shift"].iter().fold(one, |s, m| s.replace(&format!("{m}-"), &format!("{m}+")))
}

fn types(by: &By, a: &Value, line: &Arc<Line>) -> Said {
    let s = text(a, "text");
    if by.is_agent() && let Some(why) = problem(s) {
        return Err(No("text", why.into()));
    }
    let names: Vec<String> = a["keys"].as_array().into_iter().flatten().filter_map(Value::as_str).map(key).collect();
    let keys = names.iter().map(|n| Key::named(n).ok_or_else(|| No("key", n.to_string()))).collect::<Result<Vec<_>, _>>()?;
    if s.is_empty() && keys.is_empty() || keys.len() > 50 {
        return Err(No("text", if keys.is_empty() { "nothing to type" } else { "more than 50 keys" }.into()));
    }
    let id = text(a, "tab");
    let mut r = may_type(by, id)?;
    if by.is_agent() && !by.asks {
        let detail: Vec<String> = [s.to_string()].into_iter().chain(names.iter().map(|k| format!("[{k}]"))).filter(|l| !l.is_empty()).collect();
        asks(Question { kind: "type".into(), what: r.name.clone(), detail: detail.join("\n"), ..of(by) }, line)?;
        r = may_type(by, id)?;
    }
    let typed = || _ = MEMORY.lock().unwrap().typed.insert(r.id.to_lowercase(), Instant::now());
    let Some(t) = term(&r.id) else {
        return call("type", json!({ "tab": r.id, "text": s, "keys": names }), SOON).inspect(|_| typed());
    };
    // For a person whole lines too: they go in as a paste.
    let said = away::typable(s);
    let ok = said.is_empty() || t.type_in(|c: &mut Core| c.text(&said));
    for (i, k) in keys.into_iter().enumerate() {
        // A program that gets the text and Return at once may take both for a paste.
        thread::sleep(Duration::from_millis(match i { 0 if said.is_empty() => 0, 0 => 200, _ => 40 }));
        t.type_in(|c| c.key(k));
    }
    typed();
    if ok { Ok(json!({ "tab": r })) } else { Err(no("ended")) }
}

/// For `/bin/sh` of whatever machine the tab is on: in that folder, with the marks that tell where
/// the command begins and how it has ended (OSC 133), and with the user's shell after it. The
/// command is a job of its own, as in a shell that somebody types into: it is what is in front, and
/// Ctrl-C ends it alone. Nobody could bring it back after Ctrl-Z.
/// `ends`: with the command.
fn begins(command: Option<&str>, cwd: Option<&str>, ends: bool) -> String {
    let cd = cwd.map_or(String::new(), |d| {
        let d = match d.strip_prefix("~/") { Some(r) => format!("~/{}", quoted(r)), None if d == "~" => "~".into(), None => quoted(d) };
        format!("cd -- {d} || exit; ")
    });
    let shell = r#"exec "${SHELL:-/bin/sh}" -l"#;
    let Some(c) = command else { return format!("exec /bin/sh -c {}", crate::git::quoted(&format!("{cd}{shell}"))) };
    let url: String = c.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-._~/".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect();
    let after = if ends { "exit $s" } else { shell };
    let all = format!("{cd}printf '\\033]133;C;cmdline_url=%s\\033\\\\' {}; trap : INT QUIT; trap '' TSTP; set -m; /bin/sh -c {}; s=$?; set +m; trap - INT QUIT TSTP; printf '\\033]133;D;%s\\033\\\\' $s; {after}", quoted(&url[..url.len().min(2000)]), crate::git::quoted(c));
    format!("exec /bin/sh -c {}", crate::git::quoted(&all))
}
/// For `sh`.
pub fn quoted(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}

fn open(by: &By, a: &Value, line: &Arc<Line>) -> Said {
    let (host, command, cwd) = (a["host"].as_str().filter(|h| !h.is_empty()), a["command"].as_str().filter(|c| !c.trim().is_empty()), a["cwd"].as_str().filter(|d| !d.is_empty()));
    let (name, waits) = (away::typable(text(a, "name")).replace(['\n', '\t'], " "), a["wait"] == true);
    let host = match host {
        Some(h) => match place(h)? { Place::Here => None, Place::At(m) => Some(m.name), Place::Service(id) => return Err(No("service", id)) },
        None => None,
    };
    if let (Some(h), Some(c)) = (&host, command) && !by.is_person() {
        allowed(by, h, Question { kind: "run".into(), detail: cwd.map_or(String::new(), |d| format!("cd {d}\n")) + c, ..Question::default() }, None, line)?;
    }
    // A Windows of one's own has another shell, which is left as it is.
    let by_sh = host.is_some() || cfg!(unix);
    let run = match (command, cwd) {
        (None, None) => None,
        (None, Some(_)) if host.is_none() => None,
        _ if by_sh => Some(begins(command, cwd.filter(|_| host.is_some() || command.is_some()), waits)),
        // PowerShell says only whether it went well, if it is not told to say more.
        _ if waits => command.map(|c| format!("{c}\nif ($?) {{ exit 0 }} elseif ($LASTEXITCODE) {{ exit $LASTEXITCODE }} else {{ exit 1 }}")),
        _ => command.map(String::from),
    };
    let id = if has_desk() {
        let v = call("open", json!({ "host": host, "command": run, "shown": command, "cwd": cwd.filter(|_| host.is_none()), "name": name, "split": a["split"], "beside": a["beside"].as_str().or(by.tab.as_deref()), "focus": a["focus"] }), SOON)?;
        v["id"].as_str().ok_or(no("start"))?.to_string()
    } else {
        if a["split"].is_string() || a["focus"] == true {
            return Err(no("desk"));
        }
        let folder = cwd.map(|d| match d.strip_prefix('~') { Some(r) if r.is_empty() || r.starts_with('/') => home() + r, _ => crate::remote::of_drive(d).unwrap_or(d.into()) });
        let id = web::web().away.opens(host.as_deref(), run.as_deref(), folder.as_deref(), name.trim()).map_err(|w| No(known(w), host.unwrap_or_default()))?;
        web::web().tabs_changed();
        mesh::changed();
        id
    };
    {
        let mut m = MEMORY.lock().unwrap();
        m.opened.insert(id.to_lowercase(), by.key.clone());
        m.typed.insert(id.to_lowercase(), Instant::now());
    }
    if !waits {
        return Ok(json!({ "id": id }));
    }
    // It may take a moment until carTerm has its program started; then until that ends.
    let since = Instant::now();
    let t = loop {
        match term(&id) {
            Some(t) => break t,
            None if since.elapsed() > Duration::from_secs(20) || line.is_over() => return Err(no("start")),
            None => thread::sleep(Duration::from_millis(20)),
        }
    };
    loop {
        {
            let mut n = t.now.lock().unwrap();
            let code = n.core.news().ran.front().and_then(|r| r.code);
            if let Some(c) = code.or(n.ended.map(|e| e.0)) {
                return Ok(json!({ "id": id, "status": c }));
            }
        }
        if line.is_over() {
            return Err(no("none"));
        }
        thread::sleep(Duration::from_millis(50));
    }
}

fn close(by: &By, a: &Value, line: &Arc<Line>) -> Said {
    let r = row(text(a, "tab"), true)?;
    let is_over = ["ended", "lost"].contains(&r.state.as_deref().unwrap_or(""));
    if !by.is_person() {
        if r.read_only && !is_over {
            return Err(no("red"));
        }
        if by.is_agent() && by.tab.as_ref().is_some_and(|t| t.eq_ignore_ascii_case(&r.id)) {
            return Err(no("own"));
        }
    }
    if a["force"] != true && !is_over && r.at_prompt != Some(true) {
        return Err(No("busy", r.command.clone().unwrap_or_default()));
    }
    let its = MEMORY.lock().unwrap().opened.get(&r.id.to_lowercase()).is_some_and(|k| *k == by.key);
    if by.is_agent() && !its {
        asks(Question { kind: "close".into(), what: r.name.clone(), detail: r.command.clone().unwrap_or_default(), ..of(by) }, line)?;
    }
    if has_desk() {
        return call("close", json!({ "tab": r.id }), SOON);
    }
    if !web::web().away.shuts(&r.id, true) {
        return Err(no("tab"));
    }
    web::web().tabs_changed();
    mesh::changed();
    Ok(Value::Null)
}

/// In its tab, as if its program had said it itself.
fn status(by: &By, a: &Value) -> Said {
    let id = a["tab"].as_str().or(by.tab.as_deref()).ok_or(no("tab"))?;
    let t = term(id).ok_or(no("tab"))?;
    let (state, says) = (text(a, "state"), text(a, "text"));
    let state = match state {
        "" if says.is_empty() && a["progress"].is_null() => "clear",
        "" => "working",
        "waiting" => "blocked",
        s if ["working", "blocked", "done", "error", "clear"].contains(&s) => s,
        _ => return Err(No("none", state.into())),
    };
    let mut s = format!("\x1b]7501;state={state}:id=carterm");
    if let Some(p) = a["progress"].as_i64() {
        s += &format!(":progress={}", p.clamp(0, 100));
    }
    if !says.is_empty() {
        s += &format!(":msg={}", crate::sys::base64(says.chars().take(200).collect::<String>().as_bytes()));
    }
    if t.says((s + "\x1b\\").as_bytes()) { Ok(Value::Null) } else { Err(no("ended")) }
}

/// `script`: a command of one has failed, and the text is why.
pub fn notify(by: &By, a: &Value) -> Said {
    let plain = |s: &str| -> String { s.chars().map(|c| if c.is_control() || c == ';' { ' ' } else { c }).take(500).collect() };
    let (title, says) = (plain(text(a, "title")), plain(text(a, "text")));
    let tab = a["tab"].as_str().or(by.tab.as_deref()).map(String::from);
    if has_desk() {
        call("notify", json!({ "tab": tab, "title": title, "text": says, "script": a["script"] }), SOON)?;
    } else if let Some(t) = tab.as_deref().and_then(term) {
        t.says(b"\x07");
    }
    let name = tab.as_deref().and_then(|t| row(t, false).ok()).map(|r| r.name);
    web::web().says(json!({ "t": "note", "tab": tab, "name": name, "title": title, "text": says, "script": a["script"] }));
    Ok(Value::Null)
}

// Files.

#[derive(Default)]
struct Files {
    held: BTreeMap<String, Weak<Line>>,
    /// Which change of all it was that wrote it last: size and time miss a quick one to the same length.
    writes: BTreeMap<String, u64>,
    last: u64,
}
static FILES: Mutex<Files> = Mutex::new(Files { held: BTreeMap::new(), writes: BTreeMap::new(), last: 0 });
static FREE: Condvar = Condvar::new();
/// Each program reads and writes files itself, but one at a time changes one (§14.5b). `hold`: it
/// waits until no other does, and has it until it has `wrote`, or its line ends.
fn file(a: &Value, line: &Arc<Line>) -> u64 {
    let key = [text(a, "machine"), text(a, "path")].join("\0");
    let mut f = FILES.lock().unwrap();
    match text(a, "do") {
        "hold" => {
            while !line.is_over() && f.held.get(&key).and_then(Weak::upgrade).is_some_and(|l| !l.is_over() && !Arc::ptr_eq(&l, line)) {
                f = FREE.wait_timeout(f, Duration::from_millis(50)).unwrap().0;
            }
            f.held.insert(key.clone(), Arc::downgrade(line));
        }
        "wrote" => {
            f.last += 1;
            if f.writes.len() > 5000 {
                f.writes.clear();
            }
            let n = f.last;
            f.writes.insert(key.clone(), n);
            f.held.remove(&key);
            FREE.notify_all();
        }
        _ => {}
    }
    f.writes.get(&key).copied().unwrap_or(0)
}

// Machines.

/// As a program gets there.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Machine {
    pub name: String,
    pub detail: String,
    pub red: bool,
    pub connected: Option<bool>,
    /// The id of its own service.
    pub service: Option<String>,
    /// `COMMAND` runs there, and what speaks SFTP.
    pub reach: Vec<String>,
    pub sftp: Vec<String>,
}
enum Place {
    Here,
    At(Box<Machine>),
    Service(String),
}
/// It is this machine.
fn is_here(name: &str) -> bool {
    ["", "local", "localhost", "here"].contains(&name) || name.eq_ignore_ascii_case(&here()) || link().who().is_some_and(|w| w.0 == name)
}
fn place(name: &str) -> Result<Place, No> {
    if is_here(name) {
        return Ok(Place::Here);
    }
    let all = machines()?;
    let one = all.iter().find(|m| m.name == name).or_else(|| all.iter().find(|m| m.name.eq_ignore_ascii_case(name) || m.service.as_deref() == Some(name)));
    if let Some(m) = one {
        return Ok(Place::At(Box::new(m.clone())));
    }
    let other = link().members().into_iter().find(|m| m.service && !m.id.is_empty() && (m.id == name || m.name.eq_ignore_ascii_case(name)));
    other.map(|m| Place::Service(m.id)).ok_or_else(|| No("host", name.into()))
}
fn machines() -> Result<Vec<Machine>, No> {
    if has_desk() {
        return serde_json::from_value(call("hosts", Value::Null, SOON)?).map_err(|e| No("none", e.to_string()));
    }
    let k = web::web().away.now().ok_or(no("desk"))?;
    Ok(k.hosts.iter().map(|h| {
        let of = |n: &str| h.web.get(n).and_then(Value::as_str).unwrap_or("").to_string();
        let is = |n: &str| h.web.get(n).is_some_and(|v| v == true);
        Machine { name: h.name.clone(), detail: of("detail"), red: is("readOnly") || of("color") == "red", connected: None, service: Some(of("serviceId")).filter(|s| !s.is_empty()), reach: h.reach.clone(), sftp: h.sftp.clone() }
    }).collect())
}
fn hosts() -> Said {
    let who = link().who();
    let mut all = machines()?;
    all.iter_mut().for_each(|m| (m.reach, m.sftp) = (vec![], vec![]));
    Ok(json!({ "here": { "name": here(), "id": who.map(|w| w.0), "system": std::env::consts::OS }, "machines": all }))
}
/// How to get there. On a Mac carTerm connects first, which may need its user. `files`: to these too.
fn way(name: &str, files: bool) -> Said {
    match place(name)? {
        Place::Here => Ok(json!({ "here": true, "name": here() })),
        Place::Service(id) => Ok(json!({ "through": id, "name": name })),
        Place::At(m) if has_desk() => call("way", json!({ "host": m.name, "files": files }), Duration::from_secs(120)),
        Place::At(m) => Ok(json!(m)),
    }
}

/// Before a program does something on a machine: whether its user has to say a word.
fn allow(by: &By, a: &Value, line: &Arc<Line>) -> Said {
    let mut q: Question = serde_json::from_value(a["ask"].clone()).unwrap_or_default();
    if !["run", "job", "write", "new", "edit"].contains(&q.kind.as_str()) {
        q.kind = "run".into();
    }
    match place(text(a, "host")) {
        Ok(Place::At(m)) => allowed(by, &m.name, q, a["job"].as_str(), line),
        _ => Ok(Value::Null),
    }
}
/// `job`: once allowed it may be waited for again without a word.
fn allowed(by: &By, host: &str, q: Question, job: Option<&str>, line: &Arc<Line>) -> Said {
    if by.is_person() {
        return Ok(Value::Null);
    }
    let red = machines()?.iter().any(|m| m.name == host && m.red);
    let all = SAID.lock().unwrap()["confirm"].as_str().unwrap_or("production").to_string();
    let key = job.map(|j| [host, j, &q.detail].join("\0"));
    {
        let m = MEMORY.lock().unwrap();
        // The setting is the Mac's own (§14.4); scripts ask for red ones whatever it says.
        let asks = match all.as_str() { "all" => by.is_agent() || red, "none" => false, _ => red };
        if !asks || m.machines.contains(host) || key.as_ref().is_some_and(|k| m.jobs.contains(k)) {
            return Ok(Value::Null);
        }
    }
    let n = asks(Question { machine: host.into(), red, always: true, ..merged(q, of(by)) }, line)?;
    let mut m = MEMORY.lock().unwrap();
    if n == 1 {
        m.machines.insert(host.into());
        drop(m);
        to_desk(json!({ "t": "allowed", "host": host }));
    } else if let Some(k) = key {
        m.jobs.insert(k);
    }
    Ok(Value::Null)
}
fn merged(q: Question, by: Question) -> Question {
    Question { by: by.by, from: by.from, ..q }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_may_be_typed() {
        assert_eq!(problem("npm test -- --watch=false"), None);
        assert!(["a\nb", "a\u{1b}[31m", "a\u{202e}b", "a\u{200b}b"].iter().all(|s| problem(s).is_some()) && problem(&"x".repeat(2001)).is_some());
    }

    #[test]
    fn keys_as_others_write_them() {
        for (n, is) in [("ctrl+c", "ctrl+c"), ("ctrl-c", "ctrl+c"), ("C-c", "ctrl+c"), ("^C", "ctrl+C"), ("M-b", "alt+b"), ("S-tab", "shift+tab"), ("ctrl-shift-up", "ctrl+shift+up"), ("up", "up"), ("^", "^")] {
            assert_eq!(key(n), is);
        }
    }

    #[test]
    fn how_a_tab_begins() {
        assert_eq!(begins(None, Some("~/a b"), false), r#"exec /bin/sh -c 'cd -- ~/'\''a b'\'' || exit; exec "${SHELL:-/bin/sh}" -l'"#);
        #[cfg(unix)]
        {
            let run = |c: &str| std::process::Command::new("/bin/sh").args(["-c", &begins(Some(c), Some("/"), true)]).output().unwrap();
            let o = run("pwd; echo 'a b'; exit 3");
            assert_eq!((String::from_utf8(o.stdout).unwrap(), o.status.code()), ("\x1b]133;C;cmdline_url=pwd%3B%20echo%20%27a%20b%27%3B%20exit%203\x1b\\/\na b\n\x1b]133;D;3\x1b\\".into(), Some(3)));
        }
    }
}

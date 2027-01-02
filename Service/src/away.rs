//! While carTerm is not there: the page is answered from here, as far as programs of this
//! service go (technical-design.md §23.8, step 3). carTerm says beforehand what it takes. On a
//! server it is always so (§23.7): the tabs are the terminals there are.
//! Locks: this one, then a terminal's, then a device's.
use crate::colour::{self, Rules};
use crate::http::Message;
use crate::input::Key;
use crate::peer::{Open, Peer, Wanted};
use crate::procs::{self, Process, Rows, Tmux};
use crate::pty::{Mode, Pty};
use crate::status::{BLOCKED, DONE, ERROR, WORKING};
use crate::tailscale::home;
use crate::term::{self, Now, Service, Term, Watch};
use crate::wire::{Look, Size};
use crate::files::{Disk, Files};
use crate::{api, core::Core, git, here, log, os, own, pictures, said, sftp::Sftp, sys};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use std::collections::BTreeMap;
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU32, Ordering::SeqCst};
use std::sync::{Arc, Mutex, OnceLock, mpsc};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

/// What carTerm leaves here for when it is closed.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Kit {
    pub mac: String,
    /// The sign of this machine: its shape and its colour.
    #[serde(default)]
    pub mark: Option<Map<String, Value>>,
    pub tabs: Vec<Tab>,
    pub hosts: Vec<Host>,
    /// A login shell of this Mac.
    pub shell: Launch,
    /// The environment of all of them.
    pub env: BTreeMap<String, String>,
    /// For the pages of before, which had their colours from here; `light` in them: others by
    /// day. A page has its own now (§23.14).
    pub colors: Value,
    /// carTerm's words, in its language: here, ended, lost; attention, blocked, permission,
    /// question, auth, error, done, working. Without them the page has its own.
    pub words: BTreeMap<String, String>,
    /// How plain output is coloured.
    #[serde(default)]
    pub rules: Option<Rules>,
    /// Closed on a device since.
    #[serde(default)]
    pub shut: Vec<String>,
    /// On a server: what the page is told of each of its tabs.
    #[serde(default)]
    pub server: Option<Map<String, Value>>,
    /// On a server: others with a service of their own, which devices reach without it
    /// (§23.11): the user's Mac.
    #[serde(default)]
    pub machines: Vec<Map<String, Value>>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Tab {
    /// That of its program.
    pub id: String,
    /// As the page is told of it (`WebTab` in the app).
    pub web: Map<String, Value>,
    /// None: this Mac.
    pub host: Option<String>,
    /// The user gave it its name.
    #[serde(default)]
    pub named: bool,
    /// Where ssh's wrapper writes how it ended.
    pub status: Option<String>,
    /// Opened on a device since; given another name there.
    #[serde(default)]
    pub new: bool,
    #[serde(default)]
    pub renamed: bool,
    /// Its connection was made anew there.
    #[serde(default)]
    pub again: bool,
    /// Its terminal on a server that is a Mac (§7.7).
    #[serde(default)]
    pub tty: Option<String>,
    /// How large the device wants it; only of those that go by one.
    pub grid: Option<(u16, u16)>,
    /// How often it has gone from one service of the network to another (§23.14): of two that
    /// have the same tab, the one with the smaller number lets go.
    #[serde(default)]
    pub times: u64,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Host {
    pub name: String,
    pub web: Map<String, Value>,
    /// Runs `COMMAND` there over the connection it has.
    #[serde(default)]
    pub reach: Vec<String>,
    /// Its files, over the same.
    #[serde(default)]
    pub sftp: Vec<String>,
    /// Tells ssh to lead to a program there, over the same (`doors.rs`). Empty: it cannot.
    #[serde(default)]
    pub lead: Vec<String>,
    /// Speaks with the service of a machine without ssh (`at.rs`). Empty: there is none to ask.
    #[serde(default)]
    pub own: Vec<String>,
    /// None: only to be looked at.
    pub launch: Option<Launch>,
    /// Runs `COMMAND` there in a terminal.
    #[serde(default)]
    pub see: Option<Launch>,
    /// How another service of the network gets there, as hosts.json has it (§23.14).
    #[serde(default, skip_serializing_if = "Map::is_empty")]
    pub way: Map<String, Value>,
}

/// `SAMPLE` stands for the tab's id in all of it.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Launch {
    pub argv: Vec<String>,
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    pub cwd: String,
    pub status: Option<String>,
}
pub const SAMPLE: &str = "00000000-0000-4000-8000-000000000000";
/// … and this for what is run on another machine, there for the tab's terminal on a Mac.
pub const COMMAND: &str = "CARTERM-COMMAND";
const TTY: &str = "ttysample";
/// How often another machine is asked what is in front there (§21.4).
const OFTEN: Duration = Duration::from_secs(4);
const PATIENCE: Duration = Duration::from_secs(8);

/// What a carTerm that comes back is told, besides which programs there are.
#[derive(Default, Serialize)]
pub struct Changes {
    /// Opened since, and those whose name or size is another.
    pub tabs: Vec<Change>,
    pub shut: Vec<String>,
}
#[derive(Serialize)]
pub struct Change {
    id: String,
    host: Option<String>,
    /// Given there; "": taken back.
    name: Option<String>,
    new: bool,
    grid: Option<(u16, u16)>,
    status: Option<String>,
    once: bool,
}

#[derive(Default)]
pub struct Meta {
    pub given_name: Option<String>,
    pub read_only: bool,
    pub hangs: &'static str,
    pub times: u64,
}

#[derive(Default)]
pub struct Away {
    kit: Mutex<Option<Kit>>,
    /// On a server: its files as they were read last (`own`).
    read: Mutex<Vec<Option<SystemTime>>>,
    /// The list of tabs as it was sent last.
    told: Mutex<Vec<u8>>,
    /// Where a server keeps what was written on a page and not saved yet.
    pub drafts: OnceLock<PathBuf>,
}

/// What a page asks for.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Asked {
    t: String,
    stream: Option<u8>,
    tab: Option<String>,
    n: Option<i64>,
    text: Option<String>,
    enter: bool,
    key: Option<String>,
    lines: Option<i64>,
    col: Option<i64>,
    row: Option<i64>,
    cols: Option<i64>,
    rows: Option<i64>,
    host: Option<String>,
    was: Option<String>,
    like: Option<String>,
    name: Option<String>,
    /// The colours of the device, for what a new tab says of itself; from a page of before:
    /// whether it is day there.
    theme: Option<String>,
    light: bool,
    /// About a repository (§22.12); in `git`: for a new tab.
    #[serde(flatten)]
    asks: git::Asked,
    tag: Option<String>,
    git: Option<git::Asked>,
    /// In `take`: the service that keeps the tab, and what the page knows of it.
    from: Option<String>,
    its: Option<Map<String, Value>>,
}

static LOOKS: AtomicU32 = AtomicU32::new(1 << 31);

type Act = Box<dyn FnOnce() + Send>;
/// One thing after the other, whoever types.
fn later(a: Act) {
    static TYPIST: OnceLock<mpsc::Sender<Act>> = OnceLock::new();
    line(&TYPIST, a);
}
/// And whoever writes to files.
fn writes(a: Act) {
    static WRITER: OnceLock<mpsc::Sender<Act>> = OnceLock::new();
    line(&WRITER, a);
}
fn line(of: &'static OnceLock<mpsc::Sender<Act>>, a: Act) {
    let to = of.get_or_init(|| {
        let (s, r) = mpsc::channel::<Act>();
        thread::spawn(move || r.into_iter().for_each(|a| a()));
        s
    });
    let _ = to.send(a);
}

/// What a script said, for the page.
fn told(status: i32, out: &[u8]) -> Value {
    json!({ "status": status, "tag": git::tag(status, out), "out": String::from_utf8_lossy(out) })
}
pub fn json(v: Value) -> Message {
    Message::text(v.to_string())
}

/// What may be typed: without the control characters that would do something in a terminal.
pub fn typable(s: &str) -> String {
    s.replace("\r\n", "\n").replace('\r', "\n").chars().filter(|c| ['\n', '\t'].contains(c) || !c.is_control()).collect()
}

/// A title as programs write it, for a tab: without the spinner before it, and without the user
/// and the computer (`AgentTabs.name` in the app).
pub fn plain(title: &str) -> String {
    let t: String = in_console(title).chars().map(|c| if c.is_control() { ' ' } else { c }).filter(|c| !matches!(*c as u32, 0x200b..=0x200f | 0x202a..=0x202e | 0x2060..=0x206f | 0xfeff | 0xfe00..=0xfe0f)).collect();
    let t = t.trim_start_matches(|c: char| !(c.is_alphanumeric() || "~/([<$#.".contains(c)));
    let word = |s: &str| !s.is_empty() && s.chars().all(|c| c.is_alphanumeric() || "_.-".contains(c));
    let t = match t.split_once(':') {
        Some((who, rest)) if who.split_once('@').is_some_and(|(a, b)| word(a) && word(b)) => rest,
        _ => t,
    }
    .trim();
    let n = t.chars().count();
    match n > 60 {
        true if t.contains('/') && !t.contains(' ') => format!("…{}", t.chars().skip(n - 59).collect::<String>()),
        true => format!("{}…", t.chars().take(59).collect::<String>()),
        _ => t.into(),
    }
}
/// What a console of Windows calls itself is the path of its shell, and then what runs in it
/// (`Administrator: C:\Windows\system32\cmd.exe - ping`): only that (`ShellTitle` in the app).
/// Git Bash says no more than its folder (`MINGW64:/c/src`).
fn in_console(t: &str) -> &str {
    if t.split_once(":/").is_some_and(|(k, _)| ["MINGW64", "MINGW32", "UCRT64", "CLANG64", "CLANGARM64", "MSYS"].contains(&k)) {
        return "";
    }
    let is_drive = |at: usize| t[..at].ends_with(|c: char| c.is_ascii_alphabetic()) && (at == 1 || t[..at - 1].ends_with([' ', '：']));
    let end = t.find(":\\").filter(|at| is_drive(*at)).and_then(|at| Some(at + t[at..].to_ascii_lowercase().find(".exe")? + 4));
    match end.map(|e| t[e..].trim_start()) {
        Some("") => "",
        Some(rest) => rest.strip_prefix("- ").unwrap_or(t),
        None => t,
    }
}
/// The title says only that this user is on this Mac, in some folder.
fn is_only_place(title: &str) -> bool {
    title.trim().split_once('@').is_some_and(|(user, rest)| std::env::var("USER").is_ok_and(|u| u == user) && rest.split_once(':').is_some_and(|(_, p)| p.trim_start().is_empty() || p.trim_start().starts_with(['~', '/'])))
}
fn folder(path: &str, home: &str) -> String {
    if path == home { "~".into() } else { path.trim_end_matches('/').rsplit('/').next().filter(|s| !s.is_empty()).unwrap_or("/").into() }
}

fn all() -> &'static Arc<Service> {
    crate::ALL.get_or_init(Default::default)
}

impl Tab {
    /// For one command, and gone with it (§22.12).
    fn once(&self) -> bool {
        self.web.get("once").is_some_and(|x| x == true)
    }
    pub fn term(&self) -> Option<Arc<Term>> {
        all().term(&self.id)
    }
    /// It goes by the device that looks at it: opened on one, and in no ssh session.
    fn is_loose(&self) -> bool {
        self.grid.is_some() && self.term().is_none_or(|t| t.now.lock().unwrap().line.is_none())
    }
}

impl Now {
    fn picture(&mut self, w: &Wanted, lines: usize) -> Option<(Vec<u8>, bool, Size)> {
        if !self.core.rests() {
            return None;
        }
        let (mut b, more) = self.core.picture_for(if w.brief { 0 } else { lines });
        if let Some(f) = &self.pictures {
            b.extend(f.notes());
        }
        let full = self.core.other_screen();
        for x in self.watch.iter_mut().filter(|x| x.stream == w.stream && x.id == w.id) {
            (x.generation, x.left_out) = (w.generation, full);
        }
        Some((b, more, self.size))
    }
}

impl Away {
    // What carTerm says.

    pub fn take(&self, k: Option<Kit>) {
        if k.is_none() {
            pictures::forget();
        }
        colour::set(k.as_ref().and_then(|k| k.rules.clone()));
        *self.kit.lock().unwrap() = k;
    }
    /// On a server: by its own files, which may be others now.
    pub fn read(&self, anyway: bool) {
        if self.kit.lock().unwrap().as_ref().is_none_or(|k| k.server.is_none()) {
            return;
        }
        let mut read = self.read.lock().unwrap();
        if !anyway && *read == own::stamp() {
            return;
        }
        // The machines of the network and those here, each as the other has it now (§23.14).
        // What is changed while this looks is looked at the next time.
        let seen = own::stamp();
        crate::machines::look();
        *read = seen;
        let o = own::load();
        o.problems.iter().for_each(|p| log(&p[1], true));
        if let Err(e) = own::ssh_folder(&o) {
            log(&format!("ssh: {e}"), true);
        }
        if let Some(k) = self.kit.lock().unwrap().as_mut() {
            o.fill(k);
            // Tabs as well as what is still to be opened.
            for i in 0..k.tabs.len() {
                let mut web = k.told(&k.tabs[i].id, k.tabs[i].host.as_deref());
                // One that is no longer in the list still is not this machine.
                if let Some(h) = k.tabs[i].host.as_deref().filter(|_| !web.contains_key("shape")) {
                    web.extend(o.sign(h, None));
                }
                let t = &mut k.tabs[i];
                ["shape", "color", "light", "readOnly", "place", "host"].iter().for_each(|w| _ = t.web.remove(*w));
                t.web.extend(web);
            }
            colour::set(k.rules.clone());
        }
    }
    /// A machine has another name: its tabs are still its own.
    pub fn renamed(&self, was: &str, name: &str) {
        for t in self.kit.lock().unwrap().iter_mut().flat_map(|k| &mut k.tabs).filter(|t| t.host.as_deref() == Some(was)) {
            t.host = Some(name.into());
        }
    }
    pub fn sessions(&self) -> usize {
        all().all().iter().filter(|t| t.now.lock().unwrap().ended.is_none()).count()
    }
    pub fn host_of(&self, tab: &str) -> Option<String> {
        self.tab(tab)?.host
    }
    /// The next login there asks nothing.
    pub fn logged_in(&self, host: &str) {
        let of: Vec<_> = self.kit.lock().unwrap().iter().flat_map(|k| &k.tabs).filter(|t| t.host.as_deref() == Some(host)).filter_map(Tab::term).collect();
        of.iter().for_each(|t| t.now.lock().unwrap().asked = false);
    }
    /// The page of that Mac is not offered here any more.
    pub fn without(&self, mac: &str) {
        self.kit.lock().unwrap().iter_mut().for_each(|k| k.machines.retain(|m| m.get("id").and_then(Value::as_str) != Some(mac)));
    }
    pub fn kit(&self) -> Option<Kit> {
        self.kit.lock().unwrap().clone()
    }
    /// A server that gives out no page has what one that does has, for a program that asks
    /// (`api.rs`). On a Mac only carTerm knows that.
    pub fn is_here(&self) {
        if cfg!(target_os = "macos") || self.kit.lock().unwrap().is_some() {
            return;
        }
        let shell = Launch { argv: vec![], env: BTreeMap::new(), cwd: home(), status: None };
        let mut k = Kit { mac: String::new(), mark: None, tabs: vec![], hosts: vec![], shell, env: own::environment().into_iter().filter_map(|(k, v)| Some((k, v.as_str()?.to_string()))).collect(), colors: Value::Null, words: BTreeMap::new(), rules: None, shut: vec![], server: Some(Map::new()), machines: vec![] };
        own::load().fill(&mut k);
        self.kit.lock().unwrap().get_or_insert(k);
        self.read(true);
    }

    pub fn changes(&self) -> Changes {
        let kit = self.kit.lock().unwrap();
        let Some(k) = kit.as_ref() else { return Changes::default() };
        let tabs = k.tabs.iter().filter(|t| t.new || t.renamed || t.again || t.grid.is_some()).map(|t| Change {
            id: t.id.clone(),
            host: t.host.clone(),
            name: t.renamed.then(|| if t.named { t.web.get("title").and_then(Value::as_str).unwrap_or("").into() } else { String::new() }),
            new: t.new,
            grid: t.grid,
            status: t.status.clone(),
            once: t.once(),
        });
        Changes { tabs: tabs.collect(), shut: k.shut.clone() }
    }

    // The list.

    /// To everybody, if it is another than before; `anyway`: to this one.
    pub fn tell(&'static self, peers: &[Arc<Peer>], anyway: Option<&Arc<Peer>>) {
        self.read(false);
        self.look_there();
        let Some((list, there)) = self.list() else { return };
        {
            let mut told = self.told.lock().unwrap();
            if *told != list {
                told.clone_from(&list);
                peers.iter().filter(|p| anyway.is_none_or(|a| !Arc::ptr_eq(a, p))).for_each(|p| p.stands(Message::text(&list[..])));
            }
        }
        if let Some(p) = anyway {
            p.stands(Message::text(list));
            self.tell_machines(p);
        }
        for p in peers {
            for (stream, _) in p.opens().iter().filter(|(_, o)| !there.contains(&o.tab)) {
                p.looks(|o| o.remove(stream));
                p.send(json(json!({ "t": "gone", "stream": stream })));
            }
        }
    }

    pub fn tell_machines(&self, p: &Peer) {
        if let Some(l) = self.kit.lock().unwrap().as_ref().filter(|k| k.server.is_some()).map(|k| &k.machines) {
            p.send(json(json!({ "t": "machines", "list": l })));
        }
    }

    /// As the page is told, and which are in it.
    fn list(&self) -> Option<(Vec<u8>, Vec<String>)> {
        let mut kit = self.kit.lock().unwrap();
        let k = kit.as_mut()?;
        k.find_all();
        let mut gone = vec![];
        let tabs: Vec<Value> = k.tabs.iter().filter_map(|t| {
            let w = k.now(t);
            if w.is_none() {
                gone.push(t.id.clone());
            }
            w.map(Value::Object)
        }).collect();
        // Its shell has ended, and nobody but devices ever saw it.
        let over: Vec<_> = k.tabs.iter().filter(|t| t.new && gone.contains(&t.id)).filter_map(Tab::term).collect();
        k.tabs.retain(|t| !((t.new || k.server.is_some()) && gone.contains(&t.id)));
        let hosts: Vec<_> = k.hosts.iter().map(|h| &h.web).collect();
        let list = json!({ "t": "tabs", "mac": k.mac, "mark": k.server.as_ref().or(k.mark.as_ref()), "server": k.server.is_some(), "tabs": tabs, "hosts": hosts, "colors": k.colors });
        let there = k.tabs.iter().map(|t| t.id.clone()).filter(|t| !gone.contains(t)).collect();
        drop(kit);
        over.iter().for_each(|t| all().forget(t));
        Some((list.to_string().into_bytes(), there))
    }

    // Looking.

    /// A device looks at a tab.
    pub fn open(&self, p: &Arc<Peer>, stream: u8, o: &Open) {
        self.close(p, Some(stream));
        let tab = self.tab(&o.tab);
        let Some(t) = tab.as_ref().and_then(Tab::term) else {
            p.looks(|o| o.remove(&stream));
            return p.send(json(json!({ "t": "gone", "stream": stream })));
        };
        self.go_by(p, stream);
        let id = LOOKS.fetch_add(1, SeqCst);
        let mut now = t.now.lock().unwrap();
        now.core.news().bell = false;
        now.core.news().board.seen();
        now.watch.push(Watch { peer: p.clone(), stream, id, generation: 0, left_out: false });
        p.begin(stream, id);
    }
    /// None: at nothing any more.
    pub fn close(&self, p: &Arc<Peer>, stream: Option<u8>) {
        for t in all().all() {
            t.now.lock().unwrap().watch.retain(|w| {
                let its = Arc::ptr_eq(&w.peer, p) && stream.is_none_or(|s| s == w.stream);
                if its {
                    p.end(w.stream, w.id);
                }
                !its
            });
        }
    }
    pub fn picture(&self, p: &Peer, w: Wanted) {
        let open = p.opens().remove(&w.stream);
        let tab = open.as_ref().and_then(|o| self.tab(&o.tab));
        let Some((o, tab)) = open.zip(tab) else { return };
        let Some(t) = tab.term() else { return };
        let lines = o.lines.clamp(0, 50_000) as usize;
        let taken = t.now.lock().unwrap().picture(&w, lines);
        let Some((b, more, z)) = taken else { return p.failed(w.stream, w.id, w.generation) };
        let head = json!({ "t": "screen", "stream": w.stream, "cols": z.cols, "rows": z.rows, "more": more && !w.brief && lines < 50_000 });
        p.picture(Wanted { brief: w.brief && more, ..w }, head.to_string().into_bytes(), &b);
    }

    fn tab(&self, id: &str) -> Option<Tab> {
        self.kit.lock().unwrap().as_ref()?.tabs.iter().find(|t| t.id.eq_ignore_ascii_case(id)).cloned()
    }

    /// Tabs opened on a device are as large as the one has room for that looked or typed last.
    fn go_by(&self, p: &Peer, stream: u8) {
        let Some(o) = p.opens().remove(&stream) else { return };
        let Some((c, r)) = o.grid.map(|(c, r)| (c.clamp(20, 500) as u16, r.clamp(5, 300) as u16)) else { return };
        let t = {
            let mut kit = self.kit.lock().unwrap();
            let Some(t) = kit.as_mut().and_then(|k| k.tabs.iter_mut().find(|t| t.id.eq_ignore_ascii_case(&o.tab))) else { return };
            if t.grid.is_none() {
                return;
            }
            t.grid = Some((c, r));
            t.term()
        };
        let Some(t) = t else { return };
        let (z, is_shown) = { let n = t.now.lock().unwrap(); (n.size, n.line.is_some()) };
        if is_shown {
            return;
        }
        let (w, h) = (z.width / z.cols.max(1) as u32, z.height / z.rows.max(1) as u32);
        t.resize(Size { cols: c, rows: r, width: w * c as u32, height: h * r as u32 });
    }

    // Doing.

    /// The terminal in that stream, if it may be typed in, and whether it goes by a device.
    fn typed_in(&self, p: &Peer, stream: Option<u8>) -> Option<(Arc<Term>, bool)> {
        let stream = stream?;
        let tab = self.tab(&p.opens().remove(&stream)?.tab)?;
        let t = tab.term()?;
        let front = t.front();
        let is_read_only = self.kit.lock().unwrap().as_ref()?.is_read_only(&tab, front.as_ref());
        if is_read_only || t.now.lock().unwrap().ended.is_some() {
            return None;
        }
        t.now.lock().unwrap().core.news().bell = false;
        self.go_by(p, stream);
        Some((t, tab.is_loose()))
    }

    /// true: the list of tabs is another now.
    pub fn said(&'static self, p: &Arc<Peer>, text: &str) -> bool {
        let Ok(a) = serde_json::from_str::<Asked>(text) else { return false };
        match a.t.as_str() {
            "open" => {
                let Some(s) = a.stream else { return false };
                let opens = p.opens();
                // Those that it has left for this one.
                for t in all().all() {
                    t.now.lock().unwrap().watch.retain(|w| !Arc::ptr_eq(&w.peer, p) || opens.contains_key(&w.stream) || { p.end(w.stream, w.id); false });
                }
                if let Some(o) = opens.get(&s) {
                    self.open(p, s, o);
                }
            }
            "close" => self.close(p, a.stream),
            "size" => _ = a.stream.map(|s| self.go_by(p, s)),
            "text" => {
                let (Some(n), Some(text)) = (a.n, a.text.map(|t| typable(&t)).filter(|t| !t.is_empty())) else { return false };
                let (to, p, enter) = (self.typed_in(p, a.stream), p.clone(), a.enter);
                later(Box::new(move || {
                    let ok = to.as_ref().is_some_and(|(t, _)| t.type_in(|c| c.text(&text)));
                    p.send(json(json!({ "t": "typed", "n": n, "ok": ok })));
                    if let Some((t, _)) = to.filter(|_| ok && enter) {
                        // A program that gets the text and Return at once may take both for a paste.
                        thread::sleep(Duration::from_millis(200));
                        t.type_in(|c| c.key(Key::named("enter").unwrap()));
                    }
                }));
            }
            "key" => {
                let Some(k) = a.key.as_deref().and_then(Key::named) else { return false };
                let Some((t, _)) = self.typed_in(p, a.stream) else { return false };
                later(Box::new(move || _ = t.type_in(|c| c.key(k))));
            }
            "wheel" | "click" => {
                let Some((x, y)) = a.col.zip(a.row) else { return false };
                // One of the Mac's windows is for its own mouse.
                let Some((t, true)) = self.typed_in(p, a.stream) else { return false };
                let lines = if a.t == "wheel" { a.lines } else { None };
                later(Box::new(move || _ = t.type_in(|c| match lines { Some(n) => c.wheel(n, x, y), None => c.click(x, y) })));
            }
            "new" => {
                let Some(id) = self.start(a.host, a.like, a.cols.zip(a.rows), own::built().look(a.theme.as_deref(), a.light), a.git) else { return false };
                // In its list first.
                self.tell(&[], Some(p));
                p.send(json(json!({ "t": "opened", "tab": id })));
                return true;
            }
            "rename" => return a.tab.is_some_and(|t| self.names(&t, a.name.as_deref().unwrap_or(""))),
            "shut" => return a.tab.is_some_and(|t| self.shuts(&t, false)),
            "reconnect" => return a.tab.is_some_and(|t| self.again(&t).is_some()),
            "take" => {
                let (Some(n), p) = (a.n, p.clone()) else { return false };
                thread::spawn(move || {
                    let why = self.take_over(a.tab, a.from.as_deref().unwrap_or(""), a.its.unwrap_or_default(), a.cols.zip(a.rows), own::built().look(a.theme.as_deref(), a.light), a.text.as_deref().unwrap_or("")).err();
                    p.send(json(json!({ "t": "take", "n": n, "why": why })));
                });
            }
            "detach" => {
                let Some(tab) = a.tab.and_then(|t| self.tab(&t)) else { return false };
                self.leaves(tab, text);
            }
            "past" => {
                let (p, text) = (p.clone(), text.to_string());
                let Some(tab) = a.tab.and_then(|t| self.tab(&t)) else { return false };
                thread::spawn(move || {
                    let b = match self.passes(&tab, &text) {
                        Some((s, b)) => (s == 0).then_some(b),
                        None => self.ask(Some(&tab), None, &text),
                    };
                    // No answer from a host: the page asks again.
                    if let Some(b) = b.filter(|b| !b.is_empty()) {
                        p.send(Message::text(b));
                    }
                });
            }
            "git" | "ports" => {
                let is_git = a.t == "git";
                let (Some(n), Some(changes)) = (a.n, if is_git { a.asks.changes() } else { Some(false) }) else { return false };
                let p = p.clone();
                thread::spawn(move || {
                    let argv = if is_git { a.asks.argv() } else { ["/bin/sh", "-c", &own::built().ports].map(String::from).into() };
                    let listeners = match &a.host {
                        _ if is_git => None,
                        None => os::listeners().map(|l| (0, l.into_bytes())),
                        Some(h) => self.service_on(h).and_then(|mut c| procs::ended(c.arg("listeners"), a.asks.patience())),
                    };
                    let mut said = match listeners {
                        Some((255, _)) => json!({ "why": "connect" }),
                        Some((s, l)) => told(s, &l),
                        None => self.run(a.host, argv, changes, a.asks.patience()),
                    };
                    if a.tag.is_some() && said["tag"].as_str() == a.tag.as_deref() {
                        said = json!({ "same": true });
                    }
                    (said["t"], said["n"]) = (a.t.into(), n.into());
                    p.send(json(said));
                });
            }
            // Files (§22.11).
            "folder" | "file" | "save" | "draft" => {
                let (p, text, is_file) = (p.clone(), text.to_string(), a.t == "file");
                let tab = a.tab.and_then(|t| self.tab(&t));
                // A place in a terminal, or where a tab is now, is of the tab's host.
                let host = match &tab { Some(t) if a.was.is_none() => t.host.clone(), _ => a.host };
                let reply = if a.t == "save" { "saved" } else { &a.t };
                let failed = a.n.map(|n| json!({ "t": reply, "n": n, "why": "none" }));
                let answer = move || {
                    let Some(b) = self.ask(tab.as_ref(), host, &text).filter(|b| !b.is_empty()) else { return failed.into_iter().for_each(|f| p.send(json(f))) };
                    // Behind a file's answer there may be its picture.
                    let (said, picture) = b.iter().position(|c| is_file && *c == b'\n').map_or((&b[..], &[][..]), |i| (&b[..i], &b[i + 1..]));
                    let mut said: Value = match serde_json::from_slice(said) { Ok(v) => v, Err(_) => return };
                    if !picture.is_empty() {
                        said["name"] = pictures::add(picture.to_vec()).into();
                    }
                    p.send(json(said));
                };
                // What is written in its order.
                if ["save", "draft"].contains(&a.t.as_str()) { writes(Box::new(answer)) } else { _ = thread::spawn(answer) }
            }
            _ => {}
        }
        false
    }

    pub fn meta(&self, id: &str, host: Option<&str>, front: Option<&Process>) -> Meta {
        let default_hangs = if host.is_none() { "here" } else { "ssh" };
        let kit = self.kit.lock().unwrap();
        let Some(k) = kit.as_ref() else {
            return Meta { given_name: None, read_only: false, hangs: default_hangs, times: 0 };
        };
        let tab = k.tabs.iter().find(|t| t.id.eq_ignore_ascii_case(id));
        let given_name = tab.filter(|t| t.named).and_then(|t| t.web.get("title").and_then(Value::as_str)).filter(|s| !s.is_empty()).map(String::from);
        let read_only = match tab {
            Some(t) => k.is_read_only(t, front),
            None => host.is_some_and(|h| k.hosts.iter().find(|x| x.name == h).is_some_and(|x| x.web.get("readOnly").is_some_and(|v| v == true))),
        };
        let raw_hangs = tab.and_then(|t| t.web.get("hangs").and_then(Value::as_str))
            .or_else(|| host.and_then(|h| k.hosts.iter().find(|x| x.name == h)).and_then(|x| x.web.get("hangs").and_then(Value::as_str)));
        let hangs = match raw_hangs {
            Some("here") => "here",
            Some("tmux") => "tmux",
            Some("kept") => "kept",
            Some("ssh") => "ssh",
            _ => default_hangs,
        };
        Meta { given_name, read_only, hangs, times: tab.map_or(0, |t| t.times) }
    }
    /// Clears Mac-exclusive size lock when a Mac detaches without closing (§25.1).
    pub fn loosen(&self, tab: &str) -> bool {
        let mut kit = self.kit.lock().unwrap();
        let Some(k) = kit.as_mut() else { return false };
        k.find_all();
        let Some(t) = k.tabs.iter_mut().find(|t| t.id.eq_ignore_ascii_case(tab)) else { return false };
        if t.grid.is_some() {
            return false;
        }
        let size = t.term().map(|x| { let n = x.now.lock().unwrap(); (n.size.cols, n.size.rows) }).unwrap_or((100, 30));
        t.grid = Some(size);
        true
    }
    /// "": it is called by its program again.
    pub fn names(&self, tab: &str, name: &str) -> bool {
        let mut kit = self.kit.lock().unwrap();
        let Some(k) = kit.as_mut() else { return false };
        k.find_all();
        let Some(t) = k.tabs.iter_mut().find(|t| t.id.eq_ignore_ascii_case(tab)) else { return false };
        let clean: String = typable(name).replace(['\n', '\t'], " ").trim().chars().take(80).collect();
        (t.named, t.renamed) = (!clean.is_empty(), true);
        t.web.insert("title".into(), clean.clone().into());
        let term = t.term();
        drop(kit);
        if let Some(term) = term {
            term.rename(&clean);
        }
        true
    }
    /// `anyway`: also one that is not to be typed in.
    pub fn shuts(&self, tab: &str, anyway: bool) -> bool {
        let mut kit = self.kit.lock().unwrap();
        let Some(k) = kit.as_mut() else { return false };
        k.find_all();
        let Some(i) = k.tabs.iter().position(|t| t.id.eq_ignore_ascii_case(tab)) else { return false };
        let term = k.tabs[i].term();
        if !anyway && k.is_read_only(&k.tabs[i], term.as_ref().and_then(|t| t.front()).as_ref()) {
            return false;
        }
        let t = k.tabs.remove(i);
        // Where its machine's own program holds the terminal (§23.14), that is told as
        // well: the program there would go on for nobody.
        let held = t.host.as_ref().and_then(|h| k.hosts.iter().find(|x| x.name == *h)).filter(|h| h.web.get("hangs").is_some_and(|v| v == "kept")).map(|h| (h.reach.clone(), t.id.to_lowercase()));
        if !t.new && k.server.is_none() {
            k.shut.push(t.id);
        }
        drop(kit);
        if let Some(t) = term && !t.close() {
            all().forget(&t);
        }
        if let Some((reach, id)) = held {
            Self::end_held(reach, id);
        }
        true
    }
    /// Ends a terminal held on `host` itself (§23.14) when `kit` is not loaded (e.g. page off).
    pub fn end_on_host(host: &str, id: &str) {
        if cfg!(target_os = "macos") || !own::one(host).is_some_and(|m| m.keeps) {
            return;
        }
        let reach = vec![own::program(), "to".into(), host.into(), "exec".into(), COMMAND.into()];
        Self::end_held(reach, id.to_lowercase());
    }
    fn end_held(reach: Vec<String>, id: String) {
        thread::spawn(move || {
            let own = format!(r#""$HOME/.carterm/bin/carterm-service" end {id}"#);
            let words: Vec<_> = reach.iter().map(|w| w.replace(COMMAND, &own)).collect();
            if let Some(p) = words.first() {
                let _ = procs::ended(Command::new(p).args(&words[1..]), PATIENCE);
            }
        });
    }

    /// The tabs and the machines as they are now, for a program (`api.rs`).
    pub fn now(&self) -> Option<Kit> {
        self.read(false);
        let mut kit = self.kit.lock().unwrap();
        let k = kit.as_mut()?;
        k.find_all();
        Some(k.clone())
    }
    /// A tab that a program opens (§24.3). `command`: in place of the shell, for `/bin/sh` of its
    /// machine; on Windows for the shell that Git brings along. None of its own folder: as a page
    /// opens one. Why not: `host`, `kept` (a red one), `start`.
    pub fn opens(&self, host: Option<&str>, command: Option<&str>, cwd: Option<&str>, name: &str) -> Result<String, &'static str> {
        self.read(false);
        let mut kit = self.kit.lock().unwrap();
        let k = kit.as_mut().ok_or("desk")?;
        let mut with = k.clone();
        let l = match host {
            None => &mut with.shell,
            Some(n) => with.hosts.iter_mut().find(|h| h.name == n).ok_or("host")?.launch.as_mut().ok_or("kept")?,
        };
        if let Some(c) = command {
            let (argv, more) = if cfg!(unix) && host.is_none() { os::line(c, k.env.get("SHELL").map(String::as_str)) } else { (crate::session::argv(host, Some(c)), None) };
            l.argv = argv;
            l.env.extend(more);
        }
        let (id, grid) = (sys::uuid(), (100, 30));
        let cwd = cwd.filter(|_| host.is_none()).map(String::from);
        let (t, status) = with.made(&id, host, cwd, Size { cols: grid.0, rows: grid.1, width: 1600, height: 1020 }, own::built().look(None, false), None).ok_or("start")?;
        t.begin(all());
        let mut web = k.told(&id, host);
        web.insert("loose".into(), true.into());
        if !name.is_empty() {
            web.insert("title".into(), name.into());
            t.rename(name);
        }
        k.tabs.push(Tab { id: id.clone(), web, host: host.map(String::from), named: !name.is_empty(), status, new: true, again: false, renamed: !name.is_empty(), tty: None, grid: Some(grid), times: 0 });
        Ok(id)
    }

    /// How ssh is told to lead to a program there; nothing, when that is this machine.
    pub fn leads(&self, host: Option<&str>) -> Result<Vec<String>, &'static str> {
        let Some(name) = host else { return Ok(vec![]) };
        let kit = self.kit.lock().unwrap();
        let h = kit.as_ref().and_then(|k| k.hosts.iter().find(|h| h.name == name)).ok_or("connect")?;
        if h.launch.is_none() { Err("red") } else if h.lead.is_empty() { Err("box") } else { Ok(h.lead.clone()) }
    }

    /// One of our scripts, here or on another machine over the connection it has.
    fn run(&self, host: Option<String>, argv: Vec<String>, changes: bool, within: Duration) -> Value {
        let (argv, env) = {
            let kit = self.kit.lock().unwrap();
            let Some(k) = kit.as_ref() else { return json!({ "why": "none" }) };
            let on = |n: &String| k.hosts.iter().find(|h| h.name == *n);
            match host.as_ref().map(on) {
                None => (os::script(argv), k.env()),
                Some(None) => return json!({ "why": "connect" }),
                Some(Some(h)) if changes && h.launch.is_none() => return json!({ "why": "red" }),
                Some(Some(h)) => {
                    let command = git::command(&argv);
                    (h.reach.iter().map(|w| w.replace(COMMAND, &command)).collect(), Default::default())
                }
            }
        };
        let Some((program, args)) = argv.split_first() else { return json!({ "why": "connect" }) };
        match procs::ended(Command::new(program).args(args).envs(env), within) {
            None => json!({ "why": "none" }),
            Some((255, _)) if host.is_some() => json!({ "why": "connect" }),
            Some((status, out)) => told(status, &out),
        }
    }

    /// Its tmux session is left; `said`: how a device asked for that.
    fn leaves(&'static self, tab: Tab, said: &str) {
        let (Some(t), said) = (tab.term(), said.to_string()) else { return };
        thread::spawn(move || {
            if tab.host.is_none() {
                return t.front().and_then(|f| Tmux::find(f.pid)).map_or((), |x| _ = x.detach());
            }
            if self.passes(&tab, &said).is_none() {
                self.there(&tab, &own::built().leave);
            }
            let mut n = t.now.lock().unwrap();
            (n.there, n.looked) = (None, None);
        });
    }

    /// What a device has asked about a tab on a machine without ssh is for the service there, which
    /// has the terminal itself: how that ended, and its answer. None: it is on no such machine.
    fn passes(&self, t: &Tab, said: &str) -> Option<(i32, Vec<u8>)> {
        procs::ended(self.service_on(t.host.as_ref()?)?.args(["passed", said]), PATIENCE)
    }
    /// What speaks with that service.
    fn service_on(&self, host: &str) -> Option<Command> {
        let own = self.kit.lock().unwrap().as_ref()?.hosts.iter().find(|h| h.name == host)?.own.clone();
        let mut c = Command::new(own.first()?);
        c.args(&own[1..]);
        Some(c)
    }
    /// … and here is that service.
    pub fn passed(&'static self, said: &str) -> Option<String> {
        let a: Value = serde_json::from_str(said).ok()?;
        // No page may have asked for the list yet.
        self.kit.lock().unwrap().as_mut()?.find_all();
        let tab = self.tab(a["tab"].as_str()?)?;
        match a["t"].as_str()? {
            "past" => String::from_utf8(self.ask(Some(&tab), None, said)?).ok(),
            "detach" => {
                self.leaves(tab, said);
                None
            }
            _ => None,
        }
    }

    /// What carTerm's own program says to a page: it has the ways to find what was said before,
    /// what a path means, and to files (`PageHelper` in the app). `host`: whose files; None: this
    /// Mac's.
    fn ask(&self, tab: Option<&Tab>, host: Option<String>, said: &str) -> Option<Vec<u8>> {
        let server = self.kit.lock().unwrap().as_ref()?.server.as_ref().map(|_| ());
        if server.is_some() {
            return self.ask_here(tab, host, said);
        }
        let mut q = json!({ "said": said });
        let env = {
            let kit = self.kit.lock().unwrap();
            let k = kit.as_ref()?;
            let on = |h: &Option<String>| k.hosts.iter().find(|x| Some(&x.name) == h.as_ref());
            if let Some(h) = &host {
                q["host"] = h.as_str().into();
                if let Some(h) = on(&host) {
                    (q["sftp"], q["red"]) = (h.sftp.clone().into(), h.launch.is_none().into());
                }
            }
            if let Some(t) = tab && t.host.is_some() {
                (q["reach"], q["marker"]) = (on(&t.host).map(|h| h.reach.clone()).into(), t.id.to_lowercase().into());
                q["front"] = t.term().and_then(|x| x.now.lock().unwrap().marks.as_ref().map(|m| m.front.clone())).into();
            }
            k.env.clone()
        };
        if let Some(t) = tab && t.host.is_none() {
            let f = t.term()?.front()?;
            (q["pid"], q["directory"]) = (f.pid.into(), f.directory().into());
        }
        let program = std::env::current_exe().ok()?.parent()?.parent()?.join("MacOS/CarTerm");
        let run = |q: &Value| {
            let mut c = Command::new(&program).arg("--for-page").env_clear().envs(&env).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
            let _ = c.stdin.take()?.write_all(q.to_string().as_bytes());
            c.wait_with_output().ok()
        };
        let Some(t) = tab.filter(|t| t.host.is_some()) else { return run(&q).map(|o| o.stdout) };
        let o = self.finding(t, |tty| {
            q["tty"] = tty.into();
            run(&q).map(|o| (o.status.code().unwrap_or(-1), o.stdout))
        });
        o.map(|(_, b)| b)
    }

    /// On a server that is a Mac (§7.7) the tab's terminal is found by a mark that comes back in
    /// its output. `run` is told what is known of it, and ends with 5 when it has sent the mark,
    /// with 4 when there is no such terminal any more.
    fn finding(&self, t: &Tab, mut run: impl FnMut(Option<&str>) -> Option<(i32, Vec<u8>)>) -> Option<(i32, Vec<u8>)> {
        let term = t.term()?;
        let mut told = t.tty.clone();
        let mut r = None;
        for _ in 0..3 {
            let tty = {
                let mut n = term.now.lock().unwrap();
                let tty = n.tty.clone().or(told.clone());
                n.hears = tty.is_none();
                tty
            };
            r = run(tty.as_deref());
            match (r.as_ref().map(|r| r.0), &tty) {
                (Some(5), _) => {
                    let heard = |_| { thread::sleep(Duration::from_millis(25)); term.now.lock().unwrap().tty.is_some() };
                    if !(0..20).any(heard) {
                        break;
                    }
                }
                (Some(4), Some(_)) => {
                    told = None;
                    let mut n = term.now.lock().unwrap();
                    if n.tty == tty {
                        n.tty = None;
                    }
                }
                _ => break,
            }
        }
        term.now.lock().unwrap().hears = false;
        r
    }

    /// Runs one of our scripts on a tab's machine, over the connection it has: its status and
    /// what it prints. Our ssh carries the tab's id there, by which its shell is found.
    fn there(&self, t: &Tab, script: &str) -> Option<(i32, Vec<u8>)> {
        let reach = self.kit.lock().unwrap().as_ref()?.hosts.iter().find(|h| Some(&h.name) == t.host.as_ref())?.reach.clone();
        let script = script.replace(SAMPLE, &t.id.to_lowercase());
        self.finding(t, |tty| {
            let own = script.replace(TTY, tty.unwrap_or(""));
            let words: Vec<_> = reach.iter().map(|w| w.replace(COMMAND, &own)).collect();
            procs::ended(Command::new(words.first()?).args(&words[1..]), PATIENCE)
        })
    }

    /// The folder of a tab on another machine and what is in front there: by the word of the
    /// service there, or by a look.
    pub fn front_there(&self, t: &Tab) -> Option<(String, Process)> {
        let told = t.term()?.now.lock().unwrap().marks.as_ref().map(|m| m.front.clone());
        procs::there(&match told {
            Some(f) => f.into_bytes(),
            None => self.there(t, &own::built().probe)?.1,
        })
    }

    /// Tabs on other machines that a device looks at and that have a full-screen program: what is
    /// in front there, asked now and then.
    fn look_there(&'static self) {
        let tabs: Vec<Tab> = self.kit.lock().unwrap().iter().flat_map(|k| &k.tabs).filter(|t| t.host.is_some()).cloned().collect();
        for (t, x) in tabs.into_iter().filter_map(|t| Some((t.clone(), t.term()?))) {
            let mut n = x.now.lock().unwrap();
            if n.ended.is_some() || !n.core.other_screen() {
                (n.there, n.looked) = (None, None);
                continue;
            }
            if n.watch.is_empty() || n.looked.is_some_and(|l| l.elapsed() < OFTEN) {
                continue;
            }
            // Until there is an answer, not again.
            n.looked = Some(Instant::now() + PATIENCE * 3);
            drop(n);
            thread::spawn(move || {
                let front = self.front_there(&t).map(|(_, p)| p);
                let mut n = x.now.lock().unwrap();
                n.there = front.map(|p| (p.pid == 0 && !p.name.is_empty(), p.writes_text()));
                n.looked = Some(Instant::now());
            });
        }
    }

    /// Of a tab on another machine what was said there, or what tmux has above its screen
    /// (`TabPast` in the app). None: there was no answer, and the page asks again.
    fn past_there(&self, t: &Tab, a: &Value) -> Option<Value> {
        let place = |s: String, k: &str| s.replace(&format!("@{k}@"), &a[k].as_i64().map_or(-1, |n| n.max(0)).to_string());
        let not = a["not"].as_array().into_iter().flatten().filter_map(Value::as_str).filter(|s| said::is_session(s)).collect::<Vec<_>>().join(" ");
        let script = own::built().past.replace("@not@", &not);
        let (status, found) = self.there(t, &["before", "after", "seen", "have"].into_iter().fold(script, place))?;
        let mut v = match status {
            255 => return None,
            0 => match Rows::there(&found) {
                Some(r) => json!({ "rows": r }),
                None => {
                    let (id, maybe, p) = said::there(&found)?;
                    let mut v = serde_json::to_value(p).expect("plain values");
                    v["id"] = id.into();
                    if maybe {
                        v["maybe"] = true.into();
                    }
                    v
                }
            },
            _ => json!({}),
        };
        (v["t"], v["n"]) = ("past".into(), a["n"].clone());
        Some(v)
    }

    /// There is no carTerm on a server: it looks itself, on another machine by its own ssh.
    fn ask_here(&self, tab: Option<&Tab>, host: Option<String>, said: &str) -> Option<Vec<u8>> {
        let a: Value = serde_json::from_str(said).ok()?;
        let far = tab.filter(|t| t.host.is_some());
        if a["t"] == "past" && let Some(t) = far {
            return self.past_there(t, &a).map(|v| v.to_string().into_bytes());
        }
        let (too_large, on) = {
            let kit = self.kit.lock().unwrap();
            let k = kit.as_ref()?;
            (k.word("large"), host.as_ref().map(|n| k.hosts.iter().find(|h| h.name == *n).cloned()))
        };
        let mut files = Files { disk: Disk::Here, red: false, home: String::new(), drafts: self.drafts.get()?.clone(), host };
        let front = tab.filter(|t| t.host.is_none()).and_then(Tab::term).and_then(|t| t.front());
        if let Some(h) = on {
            files.red = h.as_ref().is_some_and(|h| h.launch.is_none());
            // What is not saved yet is here, whoever has the file.
            if let Some(h) = h.filter(|_| a["t"] != "draft") {
                // Some logins get no files; over the connection that there is now, what gives them is run.
                let direct = || [&h.sftp[..], &["direct".to_string()]].concat();
                let started = Sftp::start(&h.sftp).or_else(|_| Sftp::start(&direct())).and_then(|mut s| Ok((s.real(".")?, s)));
                let Ok((home, s)) = started else {
                    let t = if a["t"] == "save" { json!("saved") } else { a["t"].clone() };
                    return Some(json!({ "t": t, "n": a["n"], "host": h.name, "path": a["path"].as_str().unwrap_or(""), "red": files.red, "ok": false, "why": "connect" }).to_string().into_bytes());
                };
                (files.home, files.disk) = (home, Disk::There(s.into()));
            }
        } else {
            files.home = os::said(&std::fs::canonicalize(home()).ok()?);
        }
        let there = far.map(|t| move || self.front_there(t).map(|(d, _)| d));
        let (v, picture) = here::answer(said, front.as_ref(), there.as_ref().map(|f| f as &dyn Fn() -> Option<String>), &files, &too_large)?;
        let mut b = v.to_string().into_bytes();
        if let Some(p) = picture {
            b.push(b'\n');
            b.extend(p);
        }
        Some(b)
    }

    /// A tab on this Mac or on a host, or where another one is; for one command about a
    /// repository, and gone with it. Returns its id.
    fn start(&self, host: Option<String>, like: Option<String>, room: Option<(i64, i64)>, look: Look, git: Option<git::Asked>) -> Option<String> {
        if git.as_ref().is_some_and(|g| !g.shows()) {
            return None;
        }
        let other = match like {
            Some(l) => Some(self.tab(&l)?),
            None => None,
        };
        let host = other.as_ref().map_or(host, |o| o.host.clone());
        // Where the other one's shell is.
        let there = other.filter(|o| o.host.is_none()).and_then(|o| o.term()?.front()?.directory()).filter(|d| os::own(d).is_dir());
        let mut kit = self.kit.lock().unwrap();
        let k = kit.as_mut()?;
        let id = sys::uuid();
        let (c, r) = room.unwrap_or((100, 30));
        let grid = (c.clamp(20, 500) as u16, r.clamp(5, 300) as u16);
        let status = k.run(&id, host.as_deref(), there, Size { cols: grid.0, rows: grid.1, width: grid.0 as u32 * 16, height: grid.1 as u32 * 34 }, look, git.as_ref())?;
        let mut web = k.told(&id, host.as_deref());
        web.insert("loose".into(), true.into());
        let once = git.is_some();
        if let Some(g) = git {
            web.insert("once".into(), true.into());
            web.insert("title".into(), typable(&g.title).chars().take(80).collect::<String>().into());
        }
        k.tabs.push(Tab { id: id.clone(), web, host, named: once, status, new: true, again: false, renamed: once, tty: None, grid: Some(grid), times: 0 });
        Some(id)
    }

    /// A terminal that a Mac wants from afar; the list finds it by itself. `command`: in place of
    /// the shell; `cwd`: where it begins, if there is such a folder.
    pub fn starts(&self, id: &str, host: Option<&str>, command: Option<&str>, cwd: Option<String>, size: Size) -> bool {
        // The list may have been changed by hand since a device last looked.
        self.read(false);
        let kit = self.kit.lock().unwrap();
        let Some(k) = kit.as_ref() else { return false };
        let cwd = cwd.filter(|d| host.is_none() && os::own(d).is_dir());
        // carTerm says how it looks once it shows it.
        let begins = |k: &Kit| k.made(id, host, cwd, size, own::built().look(None, false), None).map(|(t, _)| t.begin_shown(all())).is_some();
        let Some(c) = command else { return begins(k) };
        // What carTerm itself has run is for the shell that every other system has; the rest is the
        // user's own, for the one that there is.
        let by_line = host.is_none() && (cfg!(unix) || c.strip_prefix("exec ").unwrap_or(c).starts_with("/bin/sh "));
        let (argv, more) = if by_line { os::line(c, k.env.get("SHELL").map(String::as_str)) } else { (crate::session::argv(host, Some(c)), None) };
        // The rest of it as ever.
        let mut k = k.clone();
        let l = match host {
            None => Some(&mut k.shell),
            Some(n) => k.hosts.iter_mut().find(|h| h.name == n).and_then(|h| h.launch.as_mut()),
        };
        let Some(l) = l else { return false };
        l.argv = argv;
        l.env.extend(more);
        begins(&k)
    }

    // From one service of the network to another (§23.14).

    /// The tabs that this service keeps, for the others: what does not change by itself, what
    /// their programs hang on, and the way to their machines.
    pub fn kept(&self) -> Value {
        let mut kit = self.kit.lock().unwrap();
        let Some(k) = kit.as_mut() else { return json!([]) };
        k.find_all();
        k.tabs.iter().filter(|t| !t.once()).filter_map(|t| {
            let w = k.now(t)?;
            let mut o: Map<String, Value> = ["id", "title", "place", "host", "shape", "color", "light", "hangs", "times", "entry"].iter().filter_map(|n| Some((n.to_string(), w.get(*n)?.clone()))).collect();
            if let Some(h) = k.hosts.iter().find(|h| Some(&h.name) == t.host.as_ref()).filter(|h| !h.way.is_empty()) {
                o.insert("entry".into(), h.way.clone().into());
            }
            Some(Value::Object(o))
        }).collect()
    }

    /// Another service has it from now on: what is here of it ends, and nobody is asked.
    pub fn let_go(&self, id: &str) -> bool {
        let term = {
            let mut kit = self.kit.lock().unwrap();
            let Some(k) = kit.as_mut() else { return false };
            let Some(i) = k.tabs.iter().position(|t| t.id.eq_ignore_ascii_case(id)) else { return false };
            let t = k.tabs.remove(i);
            // carTerm, when it is back, closes its own.
            if !t.new && k.server.is_none() {
                k.shut.push(t.id.clone());
            }
            t.term()
        };
        if let Some(t) = term && !t.close() {
            all().forget(&t);
        }
        true
    }

    /// For a service that takes a tab over from here: where its shell is, how large it is, and
    /// its picture.
    pub fn given(&self, id: &str) -> Option<(Value, Vec<u8>)> {
        let t = self.tab(id)?;
        let x = t.term()?;
        let cwd = t.host.as_ref().and_then(|_| self.front_there(&t)).map(|(d, _)| d).filter(|d| d.starts_with('/'));
        let mut n = x.now.lock().unwrap();
        Some((json!({ "t": "gave", "cwd": cwd, "times": t.times, "cols": n.size.cols, "rows": n.size.rows }), n.whole()))
    }

    /// A tab that another service of the network keeps, or kept until it was gone, is this one's
    /// from now on: opened under its id, on the machine that its program is on. Its program goes
    /// on where it hangs on something there (`hangs`); else there is a new login, below what the
    /// tab showed. The other service lets go when it hears of it. Why not: `here`: it is on that
    /// service's own machine; `host`: there is no way from here to its machine; `none`.
    /// `its`: what whoever asks knows of the tab, as the service that keeps it told it. `room`:
    /// how large the screen is that asks. `line`: said below what the tab showed.
    pub fn take_over(&'static self, tab: Option<String>, from: &str, its: Map<String, Value>, room: Option<(i64, i64)>, look: Look, line: &str) -> Result<(), &'static str> {
        self.taken(tab, from, its, room, look, line)?;
        crate::web::web().tabs_changed();
        crate::mesh::changed();
        Ok(())
    }
    fn taken(&self, tab: Option<String>, from: &str, its: Map<String, Value>, room: Option<(i64, i64)>, look: Look, line: &str) -> Result<(), &'static str> {
        let id = tab.filter(|t| t.len() == 36 && t.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')).ok_or("none")?;
        let text = |k: &str| its.get(k).and_then(Value::as_str).map(str::trim).filter(|s| !s.is_empty());
        let host = text("host").filter(|h| own::is_name(h)).ok_or("here")?.to_string();
        // Asked twice, when the answer to the first was lost.
        if self.tab(&id).is_some() {
            return Ok(());
        }
        // What the one that keeps it says, if it is there to be asked.
        let given = crate::mesh::give(from, &id);
        let times = [its.get("times").and_then(Value::as_u64), given.as_ref().map(|g| g.times), crate::mesh::times_of(from, &id)].into_iter().flatten().max().unwrap_or(0) + 1;
        // A machine that is not in the list here comes into it, as the other one has it. A
        // service that gives out no page has no list of tabs: whoever asked opens it through
        // it as before (`shell <id> to <machine>`), and it holds the terminal.
        let is_server = self.kit.lock().unwrap().as_ref().ok_or("no list")?.server.is_some();
        if is_server && own::one(&host).is_none() {
            let way = its.get("entry").and_then(Value::as_object).filter(|e| e.contains_key("hostName")).cloned().ok_or("host")?;
            own::keep(None, &host, way).map_err(|_| "host")?;
        }
        self.read(is_server);
        let mut kit = self.kit.lock().unwrap();
        let k = kit.as_mut().ok_or("none")?;
        let on = k.hosts.iter().position(|h| h.name == host && h.launch.is_some()).ok_or("host")?;
        let grid = { let (c, r) = room.or(given.as_ref().map(|g| g.grid)).unwrap_or((100, 30)); (c.clamp(20, 500) as u16, r.clamp(5, 300) as u16) };
        let size = Size { cols: grid.0, rows: grid.1, width: grid.0 as u32 * 16, height: grid.1 as u32 * 34 };
        // A new login begins where the shell was, if that is known and nothing else is run.
        let mut with = k.clone();
        let hangs = with.hosts[on].web.get("hangs").and_then(Value::as_str).unwrap_or("ssh").to_string();
        let argv = &mut with.hosts[on].launch.as_mut().expect("looked for").argv;
        // As the one that keeps it says; else as whoever asks knows it (carTerm, of a tab of its own).
        let cwd = given.as_ref().and_then(|g| g.cwd.clone()).or_else(|| text("cwd").filter(|d| d.starts_with('/') && d.len() <= 4096).map(String::from));
        if let Some(d) = cwd.as_ref().filter(|_| hangs == "ssh" && argv.last() == Some(&host) && argv.iter().rev().nth(1).is_some_and(|w| w == "to")) {
            let there = format!(r#"cd {} 2>/dev/null; [ -e "$HOME/.hushlogin" ] || cat /run/motd.dynamic /etc/motd 2>/dev/null; exec "${{SHELL:-/bin/sh}}" -l"#, format!("'{}'", d.replace('\'', r"'\''")));
            argv.extend(["run".to_string(), format!("exec /bin/sh -c {}", git::quoted(&there))]);
        }
        let (t, status) = with.made(&id, Some(&host), None, size, look, None).ok_or("host")?;
        // What it showed, and a line of the page's below it.
        if let Some(p) = given.as_ref().map(|g| &g.picture).filter(|p| hangs == "ssh" && !p.is_empty()) {
            let mut n = t.now.lock().unwrap();
            n.core.write(p);
            let line: String = typable(line).replace(['\n', '\t'], " ").chars().take(120).collect();
            n.core.write(format!("\x1b[0m\r\n\x1b[2m{line}\x1b[0m\r\n").as_bytes());
            n.core.answers();
        }
        t.begin(all());
        let mut web = k.told(&id, Some(&host));
        web.insert("loose".into(), true.into());
        let named = text("title").filter(|_| its.get("named").is_some_and(|n| n == true));
        if let Some(n) = named {
            let clean: String = typable(n).chars().take(80).collect();
            t.rename(&clean);
            web.insert("title".into(), clean.into());
        }
        k.tabs.push(Tab { id, web, host: Some(host), named: named.is_some(), status, new: true, again: false, renamed: named.is_some(), tty: None, grid: Some(grid), times });
        Ok(())
    }

    /// Its connection is lost: another one, in the same tab.
    fn again(&self, tab: &str) -> Option<()> {
        let old = {
            let mut kit = self.kit.lock().unwrap();
            let k = kit.as_mut()?;
            let i = k.tabs.iter().position(|t| t.id.eq_ignore_ascii_case(tab))?;
            let old = k.tabs[i].term().filter(|_| k.can_go_on(&k.tabs[i]))?;
            let (size, ended, look) = { let n = old.now.lock().unwrap(); (n.size, n.ended.is_some(), n.core.looks().clone()) };
            if !ended {
                return None;
            }
            let status = k.run(tab, k.tabs[i].host.clone().as_deref(), None, size, look, None)?;
            (k.tabs[i].status, k.tabs[i].again, k.tabs[i].tty) = (status, true, None);
            old
        };
        let looks = std::mem::take(&mut old.now.lock().unwrap().watch);
        for w in looks {
            w.peer.end(w.stream, w.id);
            if let Some(o) = w.peer.opens().get(&w.stream) {
                self.open(&w.peer, w.stream, o);
            }
        }
        Some(())
    }
}

impl Kit {
    /// What programs find in their environment. On Windows no login shell sees to it, so it is as of
    /// now: what has been installed since is there in a new tab, as in one of its own terminals.
    pub fn env(&self) -> BTreeMap<String, String> {
        #[cfg(windows)]
        return os::login();
        #[cfg(unix)]
        self.env.clone()
    }

    /// What a page is told of a tab on that machine, whatever happens in it.
    fn told(&self, id: &str, host: Option<&str>) -> Map<String, Value> {
        let on = host.and_then(|n| self.hosts.iter().find(|h| h.name == n));
        let mut web = Map::from_iter([("id".to_string(), Value::from(id)), ("place".into(), host.map_or(self.word("here"), String::from).into())]);
        if let Some(h) = host {
            web.insert("host".into(), h.into());
        }
        for n in ["shape", "color", "light", "readOnly"] {
            if let Some(v) = on.and_then(|h| h.web.get(n)) {
                web.insert(n.into(), v.clone());
            }
        }
        web
    }
    fn word(&self, k: &str) -> String {
        self.words.get(k).cloned().unwrap_or(k.into())
    }
    /// What cannot be known here is not to be typed in: a host tagged red, or an ssh of one's own
    /// to somewhere else than a host that is none.
    pub fn is_read_only(&self, t: &Tab, front: Option<&Process>) -> bool {
        if t.web.get("readOnly").is_some_and(|v| v == true) && t.host.is_some() {
            return true;
        }
        let Some(p) = front.filter(|p| self.server.is_none() && t.host.is_none() && p.name == "ssh") else { return false };
        !self.hosts.iter().any(|h| h.launch.is_some() && p.args.iter().skip(1).any(|a| *a == h.name))
    }
    /// On a server: tabs of the terminals that ssh sessions have opened, in their order.
    fn find_all(&mut self) {
        if self.server.is_none() {
            return;
        }
        let mut new: Vec<_> = all().all().into_iter().filter(|t| !self.tabs.iter().any(|x| x.id.eq_ignore_ascii_case(&t.id))).filter(|t| { let n = t.now.lock().unwrap(); n.ended.is_none() && !n.closed }).collect();
        new.sort_by_key(|t| t.started);
        for t in new {
            let mut web = self.told(&t.id, t.host.as_deref());
            let (given, grid) = {
                let n = t.now.lock().unwrap();
                (n.given_name.clone(), n.loose.then_some((n.size.cols, n.size.rows)))
            };
            let named = given.is_some();
            if let Some(g) = given {
                web.insert("title".into(), g.into());
            }
            self.tabs.push(Tab { id: t.id.clone(), web, host: t.host.clone(), named, status: None, new: false, again: false, renamed: named, tty: None, grid, times: 0 });
        }
    }
    fn can_go_on(&self, t: &Tab) -> bool {
        self.hosts.iter().any(|h| Some(&h.name) == t.host.as_ref() && h.launch.is_some())
    }

    /// Starts what a tab runs, and has the service look after it. Returns where ssh's status
    /// goes; None: it does not start.
    fn run(&self, id: &str, host: Option<&str>, cwd: Option<String>, size: Size, look: Look, git: Option<&git::Asked>) -> Option<Option<String>> {
        let (t, status) = self.made(id, host, cwd, size, look, git)?;
        t.begin(all());
        Some(status)
    }
    fn made(&self, id: &str, host: Option<&str>, cwd: Option<String>, size: Size, look: Look, git: Option<&git::Asked>) -> Option<(Arc<Term>, Option<String>)> {
        let on = match host {
            Some(n) => Some(self.hosts.iter().find(|h| h.name == n)?),
            None => None,
        };
        let mut l = on.map_or(Some(&self.shell), |h| if git.is_some() { h.see.as_ref() } else { h.launch.as_ref() })?.clone();
        match git {
            Some(g) if on.is_some() => l.argv.iter_mut().for_each(|w| *w = w.replace(COMMAND, &g.command())),
            Some(g) if cfg!(windows) => (l.argv, l.status) = (os::script(g.argv()), None),
            // The user's own pager is where their login shell finds it.
            Some(g) => {
                let shell = self.env.get("SHELL").cloned().filter(|s| !s.is_empty()).unwrap_or("/bin/sh".into());
                let login = ["zsh", "bash", "fish", "ksh"].iter().any(|n| shell.ends_with(&format!("/{n}")));
                l.argv = [shell].into_iter().chain(login.then(|| "-l".into())).chain(["-c".into(), g.command()]).collect();
                l.status = None;
            }
            None => {}
        }
        let own = |s: &String| s.replace(SAMPLE, &id.to_lowercase());
        let mut env = self.env();
        env.extend(l.env.iter().map(|(k, v)| (k.clone(), own(v))));
        let status = l.status.as_ref().map(own);
        if let Some(s) = &status {
            let _ = std::path::Path::new(s).parent().map(std::fs::create_dir_all);
            let _ = std::fs::remove_file(s);
        }
        api::environment(id, &mut env);
        let pty = match Pty::start(l.argv.iter().map(own).collect(), cwd.unwrap_or(l.cwd.clone()), env, size) {
            Ok(p) => p,
            Err(e) => {
                log(&format!("web: no new tab: {e}"), true);
                return None;
            }
        };
        let mut now = Now::new(Core::new(size), size);
        now.leave(0, look);
        let t = Term::new(id.into(), host.map(String::from), pty, term::milliseconds(), now);
        all().add(&t);
        Some((t, status))
    }

    /// A tab as it stands; None: it is over.
    pub fn now(&self, t: &Tab) -> Option<Map<String, Value>> {
        let x = t.term()?;
        let front = x.front();
        let is_local = t.host.is_none();
        let waits = is_local && front.as_ref().is_some_and(|p| procs::is_shell(&p.name));
        let (title, full, at_prompt, ended, top, bell, progress) = {
            let mut now = x.now.lock().unwrap();
            if waits {
                now.core.news().board.ended();
                now.core.news().progress = None;
            }
            let title = String::from_utf8_lossy(now.core.title()).into_owned();
            let (full, at_prompt, ended) = (now.core.other_screen(), now.core.at_prompt(), now.ended.is_some());
            let n = now.core.news();
            (title, full, at_prompt, ended, n.board.top().cloned(), n.bell, n.progress)
        };
        let mut w = t.web.clone();
        for k in ["key", "over", "broken", "busy", "secret", "tmux", "whole", "state", "words", "detail", "progress", "readOnly"] {
            w.remove(k);
        }
        if ended {
            let is_lost = !t.once() && match &self.server {
                // Its program is ssh itself.
                Some(_) => !is_local && x.now.lock().unwrap().ended.is_some_and(|(s, _)| s == 255),
                // login says 0 whatever happened.
                None => t.status.as_ref().and_then(|p| std::fs::read_to_string(p).ok()).and_then(|s| s.trim().parse::<i32>().ok()).unwrap_or(0) != 0,
            };
            if !is_lost {
                return None;
            }
            w.insert("broken".into(), self.word("lost").into());
            if self.can_go_on(t) {
                w.insert("over".into(), true.into());
            }
        }
        if !t.named {
            let said = if is_local && is_only_place(&title) { String::new() } else { plain(&title) };
            let name = match () {
                _ if !said.is_empty() => said,
                _ if !is_local => t.host.clone().unwrap_or_default(),
                _ if waits => front.as_ref().and_then(Process::directory).map_or(self.word("here"), |d| folder(&d, &self.shell.cwd)),
                _ => front.as_ref().map(Process::effective).filter(|n| !n.is_empty()).unwrap_or(self.word("here")),
            };
            w.insert("title".into(), name.into());
        }
        if let Some(s) = &self.server {
            if is_local {
                w.extend(s.clone());
            }
            w.insert("loose".into(), t.is_loose().into());
        }
        // carTerm says it of its own tabs; of the others, their machine does.
        if !w.contains_key("hangs") {
            let hangs = if is_local { Some("here") } else { self.hosts.iter().find(|h| Some(&h.name) == t.host.as_ref()).map_or(Some("ssh"), |h| h.web.get("hangs").and_then(Value::as_str)) };
            w.insert("hangs".into(), hangs.unwrap_or("ssh").into());
        }
        if t.times > 0 {
            w.insert("times".into(), t.times.into());
        }
        if t.named {
            w.insert("named".into(), true.into());
        }
        if self.is_read_only(t, front.as_ref()) {
            w.insert("readOnly".into(), true.into());
        }
        if ended {
            return Some(w);
        }
        if !waits && !at_prompt {
            w.insert("busy".into(), true.into());
        }
        let line = x.pty.line();
        if line == Mode::Hidden {
            w.insert("secret".into(), true.into());
        }
        if self.server.is_some() && !is_local {
            let mut now = x.now.lock().unwrap();
            now.asked |= line == Mode::Hidden;
            // It is let in: with a key it need not ask again.
            if now.asked && line == Mode::Raw {
                w.insert("key".into(), x.host.clone().into());
            }
        }
        if full && is_local && let Some(p) = &front {
            if Tmux::find(p.pid).is_some() {
                w.insert("tmux".into(), true.into());
            } else if !p.writes_text() {
                w.insert("whole".into(), true.into());
            }
        }
        if full && let Some((tmux, text)) = x.now.lock().unwrap().there.filter(|_| !is_local) {
            if tmux || !text {
                w.insert(if tmux { "tmux" } else { "whole" }.into(), true.into());
            }
        }
        let (state, words) = match top.as_ref().map(|r| (r.state, r.kind)) {
            Some((BLOCKED, k)) => ("blocked", ["blocked", "permission", "question", "auth"].get(k as usize).copied().unwrap_or("blocked")),
            Some((ERROR, _)) => ("error", "error"),
            Some((DONE, _)) => ("done", "done"),
            _ if bell => ("attention", ""),
            Some((WORKING, _)) => ("working", "working"),
            _ => ("", ""),
        };
        if !state.is_empty() {
            w.insert("state".into(), state.into());
        }
        if !words.is_empty() {
            w.insert("words".into(), self.word(words).into());
        }
        if ["blocked", "error"].contains(&state) && let Some(s) = top.as_ref().and_then(|r| r.says.as_ref()) {
            w.insert("detail".into(), s.chars().take(200).collect::<String>().into());
        }
        if let Some(n) = progress.or(top.and_then(|r| r.progress)) {
            w.insert("progress".into(), n.into());
        }
        Some(w)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        for (t, is) in [
            (r"Administrator: C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe", ""), (r"管理员：C:\Windows\system32\cmd.exe - ping -t ::1", "ping -t ::1"), (r"D:\my tools\pwsh.EXE", ""),
            ("MINGW64:/c/Users/me/网店 shop", ""), ("UCRT64:/", ""), ("MINGW64: a talk", "MINGW64: a talk"),
            ("vim a.exe", "vim a.exe"), (r"C:\work\notes.txt", r"C:\work\notes.txt"), (r"C:\a.exe is new", r"C:\a.exe is new"),
            ("✳ Fix the build", "Fix the build"), ("⠐ 正在写文档", "正在写文档"), ("ml@gpu-box: ~/train", "~/train"), ("~/src", "~/src"), ("", ""), ("a\tb", "a b"),
            ("/very/long/path/that/goes/on/and/on/and/on/and/on/and/on/and/on/to/the/end.txt", "…/path/that/goes/on/and/on/and/on/and/on/and/on/and/on/to/the/end.txt"),
        ] {
            let p = plain(t);
            assert!(p == is || p.chars().count() == 60 && is.ends_with(&p[p.char_indices().nth(1).unwrap().0..]), "{t}: {p}");
        }
        assert_eq!((folder("/Users/me", "/Users/me"), folder("/Users/me/src/", "/Users/me"), folder("/", "/Users/me")), ("~".into(), "src".into(), "/".into()));
        assert_eq!(typable("a\r\nb\u{1b}[31m\u{7f}\t中"), "a\nb[31m\t中");
    }

    #[test]
    fn loosen_clears_mac_size_lock() {
        let away = Away::default();
        let tab = Tab { id: "3f2504e0-4f89-41d3-9a0c-0305e82c3301".into(), web: Map::new(), host: None, named: false, status: None, new: false, renamed: false, again: false, tty: None, grid: None, times: 0 };
        let shell = Launch { argv: vec![], env: BTreeMap::new(), cwd: "/".into(), status: None };
        away.take(Some(Kit { mac: String::new(), mark: None, tabs: vec![tab], hosts: vec![], shell, env: BTreeMap::new(), colors: Value::Null, words: BTreeMap::new(), rules: None, shut: vec![], server: Some(Map::new()), machines: vec![] }));
        assert!(away.loosen("3F2504E0-4F89-41D3-9A0C-0305E82C3301"));
        assert!(!away.loosen("3F2504E0-4F89-41D3-9A0C-0305E82C3301"));
        assert!(away.tab("3f2504e0-4f89-41d3-9a0c-0305e82c3301").unwrap().grid.is_some());
    }
}
